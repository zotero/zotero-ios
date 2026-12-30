//
//  SpotlightIndexController.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import Combine
import CoreSpotlight
import UIKit

import CocoaLumberjackSwift
import RealmSwift
import RxCocoa
import RxSwift

/// Keeps My Library in the Spotlight index, which is also used by Siri.
@available(iOS 18.0, *)
@MainActor
final class SpotlightIndexController: NSObject {
    /// Increment when indexed content changes, so that the library is indexed again.
    private static let version = 1
    private static let batchSize = 100
    /// Joins changes which are close to each other. Sync also starts shortly after the app enters foreground.
    private static let updateDelay: RxTimeInterval = .seconds(3)
    /// Limits work which is repeated when the app is terminated during an update.
    private static let saveInterval: TimeInterval = 5

    /// Content of the index is available only while the device is unlocked, same as for intents.
    private let index = CSSearchableIndex(name: "org.zotero.MyLibrary", protectionClass: .complete)
    private let manifestFile = Files.spotlightIndexManifest
    private unowned let controllers: Controllers
    private unowned let session: IntentSession
    private var sessionCancellable: AnyCancellable?
    private var disposeBag = DisposeBag()
    private var libraryTokens: [NotificationToken] = []
    /// Loaded when it's needed for the first time.
    private var manifest: SpotlightIndexManifest?
    /// The index can't be modified by multiple tasks at a time, so each task waits for the previous one.
    private var task: Task<Void, Error>?

    init(controllers: Controllers, session: IntentSession) {
        self.controllers = controllers
        self.session = session
        super.init()
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        index.indexDelegate = self
        sessionCancellable = controllers.userInitialized.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateSession()
        }
    }

    // MARK: - Reindexing requested by the system

    func reindex(_ keys: [String], of kind: IndexedContent.Kind) async throws {
        DDLogInfo("SpotlightIndexController: system requested \(keys.count) objects of kind \(kind)")
        try await reindex { $0.setPending(keys, of: kind) }
    }

    func reindexAll(of kind: IndexedContent.Kind) async throws {
        DDLogInfo("SpotlightIndexController: system requested all objects of kind \(kind)")
        try await reindex { $0.setAllPending(of: kind) }
    }

    private func reindex(_ setPending: (inout SpotlightIndexManifest) -> Void) async throws {
        guard Defaults.shared.spotlightIndexEnabled else { return }
        _ = try await session.userControllers()
        await loadManifest()
        if var manifest {
            setPending(&manifest)
            self.manifest = manifest
            try await saveManifest()
        }
        update()
        // The update can be replaced by a newer one, which then indexes requested objects as well.
        while let task {
            let result = await task.result
            guard task == self.task else { continue }
            return try result.get()
        }
    }

    // MARK: - Observing

    private func updateSession() {
        disposeBag = DisposeBag()
        libraryTokens = []
        guard let userControllers = controllers.userControllers else {
            clear()
            return
        }

        let libraryChanged = PublishSubject<Void>()
        do {
            try userControllers.dbStorage.perform(on: .main) { coordinator in
                libraryTokens = try IndexedContent.observe(in: coordinator) { libraryChanged.on(.next(())) }
            }
        } catch let error {
            DDLogError("SpotlightIndexController: can't observe library - \(error)")
        }

        let center = NotificationCenter.default.rx
        let isInForeground = Observable.merge(
            center.notification(UIApplication.willEnterForegroundNotification).map({ _ in true }),
            center.notification(UIApplication.didEnterBackgroundNotification).map({ _ in false })
        )
        .startWith(UIApplication.shared.applicationState != .background)
        .share(replay: 1)

        center.notification(.spotlightIndexEnabledChanged)
            .subscribe(onNext: { [weak self] _ in
                if Defaults.shared.spotlightIndexEnabled {
                    libraryChanged.on(.next(()))
                } else {
                    self?.clear()
                }
            })
            .disposed(by: disposeBag)

        isInForeground
            .filter({ !$0 && Defaults.shared.spotlightIndexEnabled })
            .subscribe(onNext: { [weak self] _ in
                self?.task?.cancel()
            })
            .disposed(by: disposeBag)

        Observable.combineLatest(isInForeground, userControllers.syncScheduler.inProgress, libraryChanged.startWith(()))
            .map({ isInForeground, isSyncing, _ in isInForeground && !isSyncing })
            .debounce(Self.updateDelay, scheduler: MainScheduler.instance)
            .filter({ $0 })
            .subscribe(onNext: { [weak self] _ in
                self?.update()
            })
            .disposed(by: disposeBag)
    }

    // MARK: - Updates

    /// The manifest is removed last, so an interrupted removal is finished by the next update.
    private func clear() {
        run { controller in
            let url = controller.manifestFile.createUrl()
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            try await controller.index.deleteAllSearchableItems()
            controller.manifest = nil
            try FileManager.default.removeItem(at: url)
            DDLogInfo("SpotlightIndexController: index removed")
        }
    }

    private func update() {
        guard Defaults.shared.spotlightIndexEnabled else {
            clear()
            return
        }
        run { controller in
            try await controller.prepareManifest()
            do {
                for kind in IndexedContent.Kind.allCases {
                    try await controller.update(kind)
                }
            } catch let error {
                try await controller.saveManifest()
                throw error
            }
        }
    }

    private func run(_ action: @escaping @MainActor (SpotlightIndexController) async throws -> Void) {
        let previousTask = task
        previousTask?.cancel()
        task = Task { [weak self] in
            _ = await previousTask?.result
            guard let self else { return }
            do {
                try Task.checkCancellation()
                try await action(self)
            } catch let error {
                if Task.isCancelled {
                    DDLogInfo("SpotlightIndexController: cancelled")
                } else {
                    DDLogError("SpotlightIndexController: can't update index - \(error)")
                }
                throw error
            }
        }
    }

    private func update(_ kind: IndexedContent.Kind) async throws {
        switch kind {
        case .collection:
            try await update(kind, entities: IndexedContent.collections)

        case .item:
            try await update(kind, entities: IndexedContent.items)

        case .note:
            try await update(kind, entities: IndexedContent.notes)

        case .annotation:
            try await update(kind, entities: IndexedContent.annotations)
        }
    }

    private func update<Entity: IndexedEntity>(
        _ kind: IndexedContent.Kind,
        entities: @escaping @Sendable (Set<String>, DbCoordinator) throws -> [Entity]
    ) async throws where Entity.ID == LibraryObjectIdentifier {
        guard let manifest else { return }
        let start = Date()
        let (current, difference) = try await session.read { coordinator in
            let current = try IndexedContent.fingerprints(of: kind, in: coordinator)
            return (current, manifest.difference(from: current, of: kind))
        }
        let readTime = Date().timeIntervalSince(start)
        guard !difference.updated.isEmpty || !difference.removed.isEmpty else { return }

        // Saved before indexing, so that objects which are deleted after an interrupted update are found and removed from the index.
        self.manifest?.setPending(difference.updated, of: kind)
        try await saveManifest()
        var lastSave = Date()

        for keys in Array(difference.removed).chunked(into: Self.batchSize) {
            try Task.checkCancellation()
            let identifiers = keys.map({ LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: $0) })
            try await index.deleteAppEntities(identifiedBy: identifiers, ofType: Entity.self)
            self.manifest?.remove(keys, of: kind)
        }

        for keys in Array(difference.updated).chunked(into: Self.batchSize) {
            try Task.checkCancellation()
            try await index.indexAppEntities(try await session.read { try entities(Set(keys), $0) })
            self.manifest?.setIndexed(keys, of: kind, fingerprints: current)
            if Date().timeIntervalSince(lastSave) > Self.saveInterval {
                try await saveManifest()
                lastSave = Date()
            }
        }

        try await saveManifest()
        DDLogInfo("SpotlightIndexController: \(kind) - indexed \(difference.updated.count), removed \(difference.removed.count), read in \(readTime)s, total \(Date().timeIntervalSince(start))s")
    }

    // MARK: - Manifest

    private func loadManifest() async {
        guard manifest == nil else { return }
        let file = manifestFile
        let loaded = await Task.detached { SpotlightIndexManifest.load(from: file) }.value
        manifest = manifest ?? loaded
    }

    private func saveManifest() async throws {
        guard let manifest else { return }
        let file = manifestFile
        try await Task.detached { try manifest.save(to: file) }.value
    }

    /// Starts with an empty index when it doesn't match the manifest.
    private func prepareManifest() async throws {
        await loadManifest()
        let userId = Defaults.shared.userId
        let state = await lastState()
        if let manifest, manifest.version == Self.version, manifest.userId == userId, state == Data(manifest.id.uuidString.utf8) { return }

        DDLogInfo("SpotlightIndexController: start with empty index")
        try await index.deleteAllSearchableItems()
        let manifest = SpotlightIndexManifest(version: Self.version, userId: userId)
        self.manifest = manifest
        try await saveManifest()
        index.beginBatch()
        try await index.endBatch(withClientState: Data(manifest.id.uuidString.utf8))
    }

    /// State is stored in the index, so it's lost together with its content.
    private func lastState() async -> Data? {
        return await withCheckedContinuation { continuation in
            index.fetchLastClientState { state, _ in
                continuation.resume(returning: state)
            }
        }
    }
}

/// Used by the system when entity queries don't support reindexing, which requires iOS 27.
@available(iOS 18.0, *)
extension SpotlightIndexController: CSSearchableIndexDelegate {
    nonisolated func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexAllSearchableItemsWithAcknowledgementHandler acknowledgementHandler: @escaping () -> Void) {
        reindexAll(acknowledgementHandler: acknowledgementHandler)
    }

    /// Identifiers are created by the system from entities and can't be converted back, so everything is indexed again.
    nonisolated func searchableIndex(
        _ searchableIndex: CSSearchableIndex,
        reindexSearchableItemsWithIdentifiers identifiers: [String],
        acknowledgementHandler: @escaping () -> Void
    ) {
        reindexAll(acknowledgementHandler: acknowledgementHandler)
    }

    private nonisolated func reindexAll(acknowledgementHandler: @escaping () -> Void) {
        nonisolated(unsafe) let acknowledgementHandler = acknowledgementHandler
        Task { @MainActor in
            DDLogInfo("SpotlightIndexController: system requested all objects")
            do {
                try await reindex { manifest in
                    IndexedContent.Kind.allCases.forEach({ manifest.setAllPending(of: $0) })
                }
            } catch let error {
                DDLogError("SpotlightIndexController: can't reindex - \(error)")
            }
            acknowledgementHandler()
        }
    }
}

#endif
