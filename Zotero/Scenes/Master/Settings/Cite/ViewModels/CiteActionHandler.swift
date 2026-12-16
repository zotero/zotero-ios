//
//  CiteActionHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 19.05.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift
import RxSwift

struct CiteActionHandler: ViewModelActionHandler, BackgroundDbProcessingActionHandler {
    typealias Action = CiteAction
    typealias State = CiteState

    private unowned let apiClient: ApiClient
    unowned let dbStorage: DbStorage
    private unowned let fileStorage: FileStorage
    let backgroundQueue: DispatchQueue
    private let scheduler: SerialDispatchQueueScheduler
    private let disposeBag: DisposeBag

    init(apiClient: ApiClient, bundledDataStorage: DbStorage, fileStorage: FileStorage) {
        let queue = DispatchQueue(label: "org.zotero.CitationStylesActionHandler.backgroundProcessing", qos: .userInitiated)
        self.apiClient = apiClient
        self.dbStorage = bundledDataStorage
        self.fileStorage = fileStorage
        self.backgroundQueue = queue
        self.scheduler = SerialDispatchQueueScheduler(queue: queue, internalSerialQueueName: "org.zotero.CitationStylesActionHandler.backgroundScheduler")
        self.disposeBag = DisposeBag()
    }

    func process(action: CiteAction, in viewModel: ViewModel<CiteActionHandler>) {
        switch action {
        case .load:
            self.loadStyles(in: viewModel)

        case .add(let style):
            self.installOrAdd(style: style, in: viewModel)

        case .importCustom(let url):
            self.importCustomStyle(from: url, in: viewModel)

        case .remove(let index):
            self.remove(at: index, in: viewModel)
        }
    }

    private func installOrAdd(style: RemoteStyle, in viewModel: ViewModel<CiteActionHandler>) {
        self.perform(request: InstallStyleDbRequest(identifier: style.id), invalidateRealm: true) { [weak viewModel] result in
            guard let viewModel = viewModel else { return }

            switch result {
            case .success(let exists) where exists:
                // Style was already stored as a hidden parent of another style, it just needs to be shown.
                self.backgroundQueue.async {
                    guard let style = self.readStyle(identifier: style.id) else { return }
                    self.update(viewModel: viewModel) { state in
                        self.insert(style: style, in: &state)
                    }
                }
                return

            case .failure(let error):
                if let error = error as? InstallStyleDbRequest.Error, case .customStyleExists(let customTitle) = error {
                    self.update(viewModel: viewModel) { state in
                        state.error = .repositoryStyleIdInUse(name: style.title, customName: customTitle)
                    }
                    return
                }

            default: break
            }

            // If it doesn't exist, we need to download and process it.
            self.add(style: style, in: viewModel)
        }
    }

    private func add(style remoteStyle: RemoteStyle, in viewModel: ViewModel<CiteActionHandler>) {
        let file = Files.style(filename: remoteStyle.name)
        let request = FileRequest(url: remoteStyle.href, destination: file)

        self.apiClient.download(request: request, queue: self.backgroundQueue)
                      .subscribe(on: self.scheduler)
                      .observe(on: self.scheduler)
                      .subscribe(with: viewModel, onError: { viewModel, error in
                          DDLogError("CitationStylesActionHandler: can't download style - \(error)")
                          self.update(viewModel: viewModel) { state in
                              state.error = .addition(name: remoteStyle.title, error: error)
                          }
                      }, onCompleted: { viewModel in
                          if let style = self.loadStyle(from: file) {
                              self.process(style: style, file: file, in: viewModel)
                          } else {
                              DDLogError("CitationStylesActionHandler: can't parse downloaded style")
                              self.update(viewModel: viewModel) { state in
                                  state.error = .addition(name: remoteStyle.title, error: nil)
                              }
                              // Try removing unsuccessful download
                              try? self.fileStorage.remove(file)
                          }
                      })
                      .disposed(by: self.disposeBag)
    }

    private func process(style: Style, file: File, in viewModel: ViewModel<CiteActionHandler>) {
        // Downloaded style can have different identifier than the one it was installed with, it still must not replace a custom style.
        if let existing = self.readStyle(identifier: style.identifier), existing.isCustom {
            DDLogError("CiteActionHandler: custom style with id \(style.identifier) is installed")
            try? self.fileStorage.remove(file)
            self.update(viewModel: viewModel) { state in
                state.error = .repositoryStyleIdInUse(name: style.title, customName: existing.title)
            }
            return
        }

        self.resolveDependency(of: style) { [weak viewModel] result in
            guard let viewModel else { return }

            switch result {
            case .success(let dependency):
                self.store(style: style, dependency: dependency?.style, createdFiles: [file] + (dependency?.createdFile.flatMap({ [$0] }) ?? []), in: viewModel)

            case .failure(let error):
                try? self.fileStorage.remove(file)
                self.update(viewModel: viewModel) { state in
                    state.error = self.error(from: error, for: style)
                }
            }
        }
    }

    // MARK: - Custom styles

    private func importCustomStyle(from url: URL, in viewModel: ViewModel<CiteActionHandler>) {
        self.backgroundQueue.async { [weak viewModel] in
            // The picker gives us a temporary copy of the file, which is not needed after it's read.
            defer {
                try? FileManager.default.removeItem(at: url)
            }

            guard let viewModel else { return }

            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch let error {
                DDLogError("CiteActionHandler: can't read custom style file - \(error)")
                self.update(viewModel: viewModel) { state in
                    state.error = .addition(name: url.lastPathComponent, error: error)
                }
                return
            }

            guard let parsedStyle = self.loadStyle(from: data, filename: nil), !(parsedStyle.dependencyId.flatMap({ Style.identifiersMatch($0, parsedStyle.identifier) }) ?? false) else {
                DDLogError("CiteActionHandler: can't parse custom style \(url.lastPathComponent)")
                self.update(viewModel: viewModel) { state in
                    state.error = .invalidCustomStyle(filename: url.lastPathComponent)
                }
                return
            }

            let existing = self.readStyle(identifier: parsedStyle.identifier)

            // Custom styles must not replace styles from the Zotero style repository.
            if let existing, !existing.isCustom {
                DDLogError("CiteActionHandler: custom style uses id of repository style \(parsedStyle.identifier)")
                self.update(viewModel: viewModel) { state in
                    state.error = .customStyleIdInUse(name: parsedStyle.title)
                }
                return
            }

            // Other styles use the existing style as their parent, so it has to stay independent.
            if let existing, parsedStyle.dependencyId != nil, self.hasDependents(identifier: existing.identifier) {
                DDLogError("CiteActionHandler: dependent custom style \(parsedStyle.identifier) is a parent of other styles")
                self.update(viewModel: viewModel) { state in
                    state.error = .customParentStyleDependent(name: parsedStyle.title)
                }
                return
            }

            // Re-imported custom style replaces the existing one. Each import is written to a new file, the previous file is removed after the database is updated.
            let style = parsedStyle.copy(identifier: existing?.identifier, filename: Self.customStyleFilename(), isCustom: true)

            self.resolveDependency(of: style) { [weak viewModel] result in
                guard let viewModel else { return }

                switch result {
                case .success(let dependency):
                    let file = Files.style(filename: style.filename)
                    do {
                        try self.fileStorage.write(data, to: file, options: .atomicWrite)
                    } catch let error {
                        DDLogError("CiteActionHandler: can't write custom style - \(error)")
                        if let file = dependency?.createdFile {
                            try? self.fileStorage.remove(file)
                        }
                        self.update(viewModel: viewModel) { state in
                            state.error = .addition(name: style.title, error: error)
                        }
                        return
                    }
                    self.store(style: style, dependency: dependency?.style, createdFiles: [file] + (dependency?.createdFile.flatMap({ [$0] }) ?? []), in: viewModel)

                case .failure(let error):
                    self.update(viewModel: viewModel) { state in
                        state.error = self.error(from: error, for: style)
                    }
                }
            }
        }
    }

    private static func customStyleFilename() -> String {
        return "custom-\(UUID().uuidString.lowercased())"
    }

    // MARK: - Parent styles

    private enum DependencyError: Swift.Error {
        case download(Swift.Error)
        case insecureUrl
        case invalid
    }

    private func error(from error: DependencyError, for style: Style) -> CiteState.Error {
        let parentId = style.dependencyId ?? ""
        switch error {
        case .download:
            return .parentStyleDownload(name: style.title, parentId: parentId)

        case .insecureUrl:
            return .insecureParentStyle(name: style.title, parentId: parentId)

        case .invalid:
            return .invalidParentStyle(name: style.title, parentId: parentId)
        }
    }

    private struct ResolvedDependency {
        let style: Style
        /// File created by downloading the parent, it should be removed if the style can't be stored.
        let createdFile: File?
    }

    /// Finds the parent of a dependent style in the database or downloads it. A downloaded parent is moved to the styles directory only after it's validated.
    /// - parameter completion: Called on `backgroundQueue` with `nil` if the style is independent.
    private func resolveDependency(of style: Style, completion: @escaping (Result<ResolvedDependency?, DependencyError>) -> Void) {
        guard let dependencyId = style.dependencyId else {
            completion(.success(nil))
            return
        }

        if let dependency = self.readStyle(identifier: dependencyId) {
            guard dependency.dependencyId == nil else {
                DDLogError("CiteActionHandler: parent style \(dependencyId) is not independent")
                completion(.failure(.invalid))
                return
            }
            completion(.success(ResolvedDependency(style: dependency, createdFile: nil)))
            return
        }

        guard let url = Style.downloadUrl(for: dependencyId) else {
            DDLogError("CiteActionHandler: can't download parent style \(dependencyId)")
            // App Transport Security doesn't allow `http` downloads.
            completion(.failure(URL(string: dependencyId)?.scheme == "http" ? .insecureUrl : .invalid))
            return
        }

        let temporaryFile = Files.temporaryFile(ext: "csl")
        let request = FileRequest(url: url, destination: temporaryFile)

        self.apiClient.download(request: request, queue: self.backgroundQueue)
                      .subscribe(on: self.scheduler)
                      .observe(on: self.scheduler)
                      .subscribe(onError: { error in
                          DDLogError("CiteActionHandler: can't download parent style \(dependencyId) - \(error)")
                          try? self.fileStorage.remove(temporaryFile)
                          // Server responded, but there is no style at the URL. Otherwise the style couldn't be downloaded.
                          completion(.failure(error.unacceptableStatusCode != nil ? .invalid : .download(error)))
                      }, onCompleted: {
                          completion(self.storeDownloadedDependency(from: temporaryFile, dependencyId: dependencyId))
                      })
                      .disposed(by: self.disposeBag)
    }

    private func storeDownloadedDependency(from temporaryFile: File, dependencyId: String) -> Result<ResolvedDependency?, DependencyError> {
        defer {
            try? self.fileStorage.remove(temporaryFile)
        }

        // Parent needs to be an independent style with matching identifier.
        guard let dependency = self.loadStyle(from: temporaryFile), dependency.dependencyId == nil, Style.isAcceptedParent(identifier: dependency.identifier, for: dependencyId) else {
            DDLogError("CiteActionHandler: downloaded parent style \(dependencyId) is invalid")
            return .failure(.invalid)
        }

        // Renamed repository style redirects to a style with new identifier, which can already be stored.
        if !Style.identifiersMatch(dependency.identifier, dependencyId), let existing = self.readStyle(identifier: dependency.identifier) {
            guard existing.dependencyId == nil else {
                DDLogError("CiteActionHandler: redirected parent style \(dependency.identifier) is not independent")
                return .failure(.invalid)
            }
            return .success(ResolvedDependency(style: existing, createdFile: nil))
        }

        // Repository parents are stored same as styles installed from the repository, so that they are updated. Other parents are custom.
        let isCustom = !Style.isRepositoryIdentifier(dependency.identifier)
        let filename = isCustom ? Self.customStyleFilename() : (URL(string: dependency.identifier)?.lastPathComponent ?? Self.customStyleFilename())
        let file = Files.style(filename: filename)

        do {
            // Parent is not in the database, so no style uses this file.
            try self.fileStorage.remove(file)
            try self.fileStorage.move(from: temporaryFile, to: file)
        } catch let error {
            DDLogError("CiteActionHandler: can't move parent style \(dependencyId) - \(error)")
            return .failure(.download(error))
        }

        return .success(ResolvedDependency(style: dependency.copy(filename: filename, isCustom: isCustom), createdFile: file))
    }

    // MARK: - Helpers

    /// Reads a style from the database. Repository styles can be referenced with both `http` and `https` identifiers.
    private func readStyle(identifier: String) -> Style? {
        for identifier in Style.equivalentIdentifiers(of: identifier) {
            if let rStyle = try? self.dbStorage.perform(request: ReadStyleDbRequest(identifier: identifier), on: self.backgroundQueue, refreshRealm: true), let style = Style(rStyle: rStyle) {
                return style
            }
        }
        return nil
    }

    private func hasDependents(identifier: String) -> Bool {
        guard let rStyle = try? self.dbStorage.perform(request: ReadStyleDbRequest(identifier: identifier), on: self.backgroundQueue, refreshRealm: true) else { return false }
        return !rStyle.dependent.isEmpty
    }

    private func loadStyle(from file: File) -> Style? {
        guard let parser = XMLParser(contentsOf: file.createUrl()) else { return nil }
        return self.loadStyle(with: parser, filename: file.name)
    }

    private func loadStyle(from data: Data, filename: String?) -> Style? {
        return self.loadStyle(with: XMLParser(data: data), filename: filename)
    }

    private func loadStyle(with parser: XMLParser, filename: String?) -> Style? {
        let delegate = StyleParserDelegate(filename: filename)
        parser.delegate = delegate

        if parser.parse(), let style = delegate.style {
            return style
        }
        return nil
    }

    /// Stores style in the database. If it fails, `createdFiles` are removed. If it succeeds, files which are no longer used are removed.
    private func store(style: Style, dependency: Style?, createdFiles: [File], in viewModel: ViewModel<CiteActionHandler>) {
        do {
            let unusedFilenames = try self.dbStorage.perform(request: StoreStyleDbRequest(style: style, dependency: dependency), on: self.backgroundQueue)

            for filename in unusedFilenames {
                try? self.fileStorage.remove(Files.style(filename: filename))
            }

            self.update(viewModel: viewModel) { state in
                self.insert(style: style, in: &state)
            }
        } catch let error {
            DDLogError("CitationStylesActionHandler: can't store style - \(error)")

            for file in createdFiles {
                try? self.fileStorage.remove(file)
            }

            self.update(viewModel: viewModel) { state in
                state.error = .addition(name: style.title, error: error)
            }
        }
    }

    private func insert(style: Style, in state: inout CiteState) {
        // Re-imported custom style replaces the original.
        if let index = state.styles.firstIndex(where: { $0.identifier == style.identifier }) {
            state.styles.remove(at: index)
        }
        let index = state.styles.index(of: style, sortedBy: { $0.title.compare($1.title, options: [.numeric], locale: Locale.autoupdatingCurrent) == .orderedAscending })
        state.styles.insert(style, at: index)
    }

    private func remove(at index: Int, in viewModel: ViewModel<CiteActionHandler>) {
        guard index < viewModel.state.styles.count else { return }

        let style = viewModel.state.styles[index]

        self.remove(style: style) { error in
            if let error = error {
                DDLogError("CiteActionHandler: can't delete style \(style.id) - \(error)")

                self.update(viewModel: viewModel) { state in
                    state.error = .deletion(name: style.title, error: error)
                }
                return
            }

            self.update(viewModel: viewModel) { state in
                if let index = state.styles.firstIndex(where: { $0.identifier == style.identifier }) {
                    state.styles.remove(at: index)
                }
            }
        }
    }

    private func remove(style: Style, completion: @escaping (Error?) -> Void) {
        self.backgroundQueue.async {
            do {
                try self._remove(style: style)

                DispatchQueue.main.async {
                    completion(nil)
                }
            } catch let error {
                DispatchQueue.main.async {
                    completion(error)
                }
            }
        }
    }

    private func _remove(style: Style) throws {
        var toRemove: [String] = []

        try self.dbStorage.perform(on: self.backgroundQueue, with: { coordinator in
            toRemove = try coordinator.perform(request: UninstallStyleDbRequest(identifier: style.identifier))

            self.resetDefaultStylesIfNeeded(removedStyle: style, coordinator: coordinator)

            coordinator.invalidate()
        })

        for identifier in toRemove {
            try? self.fileStorage.remove(Files.style(filename: identifier))
        }
    }

    private func resetDefaultStylesIfNeeded(removedStyle style: Style, coordinator: DbCoordinator) {
        let quickCopyRemoved = style.identifier == Defaults.shared.quickCopyStyleId
        let exportRemoved = style.identifier == Defaults.shared.exportStyleId

        guard quickCopyRemoved || exportRemoved else { return }

        let resetRemoved: (String) -> Void = { newId in
            if quickCopyRemoved {
                Defaults.shared.quickCopyStyleId = newId
            }
            if exportRemoved {
                Defaults.shared.exportStyleId = newId
            }
        }

        if let defaultStyle = try? coordinator.perform(request: ReadStyleDbRequest(identifier: "http://www.zotero.org/styles/chicago-note-bibliography")) {
            resetRemoved(defaultStyle.identifier)
        } else if let availableStyle = try? coordinator.perform(request: ReadStylesDbRequest()).first {
            resetRemoved(availableStyle.identifier)
        } else {
            resetRemoved("")
        }
    }

    private func loadStyles(in viewModel: ViewModel<CiteActionHandler>) {
        do {
            let rStyles = try self.dbStorage.perform(request: ReadInstalledStylesDbRequest(), on: .main)
            let styles = Array(rStyles.compactMap(Style.init))

            self.update(viewModel: viewModel) { state in
                state.styles = styles
            }
        } catch let error {
            self.update(viewModel: viewModel) { state in
                state.error = .loading(error)
            }
        }
    }
}
