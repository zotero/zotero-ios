//
//  HtmlEpubReaderActionHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 14.09.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import RealmSwift

final class HtmlEpubReaderActionHandler: ViewModelActionHandler, BackgroundDbProcessingActionHandler {
    typealias Action = HtmlEpubReaderAction
    typealias State = HtmlEpubReaderState

    unowned let dbStorage: DbStorage
    private unowned let schemaController: SchemaController
    private unowned let htmlAttributedStringConverter: HtmlAttributedStringConverter
    private unowned let dateParser: DateParser
    private unowned let fileStorage: FileStorage
    private unowned let idleTimerController: IdleTimerController
    private unowned let lastReadWatcher: LastReadWatcher
    let backgroundQueue: DispatchQueue
    /// Number of document saves per annotation key which were not written to the database yet. While an annotation has pending writes, the document
    /// is ahead of the database, so database changes of that annotation are not sent back to the document.
    private var pendingDocumentWriteCountByKey: [String: Int] = [:]

    init(
        dbStorage: DbStorage,
        schemaController: SchemaController,
        htmlAttributedStringConverter: HtmlAttributedStringConverter,
        dateParser: DateParser,
        fileStorage: FileStorage,
        idleTimerController: IdleTimerController,
        lastReadWatcher: LastReadWatcher
    ) {
        self.dbStorage = dbStorage
        self.schemaController = schemaController
        self.htmlAttributedStringConverter = htmlAttributedStringConverter
        self.dateParser = dateParser
        self.fileStorage = fileStorage
        self.idleTimerController = idleTimerController
        self.lastReadWatcher = lastReadWatcher
        backgroundQueue = DispatchQueue(label: "org.zotero.Zotero.HtmlEpubReaderActionHandler.queue", qos: .userInteractive)
    }

    deinit {
        DDLogInfo("HtmlEpubReaderActionHandler deinitialized")
    }

    func process(action: HtmlEpubReaderAction, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        switch action {
        case .toggleTool(let tool):
            toggle(tool: tool, in: viewModel)

        case .initialiseReader:
            initialise(in: viewModel)

        case .deinitialiseReader:
            deinitialise(in: viewModel)

        case .loadDocument:
            load(in: viewModel)

        case .removeAnnotation(let key):
            removeAnnotation(key: key, in: viewModel)

        case .startReadAloudAnnotationSession:
            startReadAloudAnnotationSession(in: viewModel)

        case .endReadAloudAnnotationSession(let annotation, let key):
            endReadAloudAnnotationSession(annotation: annotation, key: key, in: viewModel)

        case .focusSelectedAnnotationInDocument:
            guard let key = viewModel.state.selectedAnnotationKey else { return }
            update(viewModel: viewModel) { state in
                state.focusDocumentKey = key
            }

        case .saveAnnotations(let params):
            saveAnnotations(params: params, in: viewModel)

        case .searchAnnotations(let term):
            searchAnnotations(for: term, in: viewModel)

        case .searchDocument(let term):
            searchDocument(term: term, viewModel: viewModel)

        case .processDocumentSearchResults(let data):
            processDocumentSearchResults(data: data, viewModel: viewModel)

        case .selectAnnotationFromSidebar(let key):
            update(viewModel: viewModel) { state in
                _select(key: key, didSelectInDocument: false, state: &state)
            }

        case .selectAnnotationFromDocument(let key):
            update(viewModel: viewModel) { state in
                _select(key: key, didSelectInDocument: true, state: &state)
            }

        case .showAnnotationPopover(let key, let rect):
            update(viewModel: viewModel) { state in
                state.annotationPopoverKey = key
                state.annotationPopoverRect = rect
                state.changes.insert(.popover)
            }

        case .setComment(let key, let comment):
            set(comment: comment, key: key, viewModel: viewModel)

        case .setCommentActive(let isActive):
            update(viewModel: viewModel) { state in
                state.selectedAnnotationCommentActive = isActive
            }

        case .setTags(let key, let tags):
            set(tags: tags, to: key, in: viewModel)

        case .deselectSelectedAnnotation:
            update(viewModel: viewModel) { state in
                _select(key: nil, didSelectInDocument: false, state: &state)
                clearAnnotationPopover(notify: true, state: &state)
            }

        case .annotationPopoverDismissed:
            update(viewModel: viewModel) { state in
                clearAnnotationPopover(notify: false, state: &state)
            }

        case .parseAndCacheComment(key: let key, comment: let comment):
            update(viewModel: viewModel, notifyListeners: false) { state in
                state.comments[key] = self.htmlAttributedStringConverter.convert(text: comment, baseAttributes: [.font: viewModel.state.commentFont])
            }

        case .parseAndCacheText(let key, let text, let font):
            updateTextCache(key: key, text: text, font: font, viewModel: viewModel)

        case .updateAnnotationProperties(let key, let type, let color, let lineWidth, let highlightText, let highlightFont):
            set(
                type: type,
                color: color,
                lineWidth: lineWidth,
                highlightText: highlightText,
                highlightFont: highlightFont,
                key: key,
                viewModel: viewModel
            )

        case .setColor(key: let key, color: let color):
            set(color: color, key: key, viewModel: viewModel)

        case .setViewState(let params):
            setViewState(params: params, in: viewModel)

        case .setViewStats(let stats):
            setViewStats(stats: stats, in: viewModel)

        case .setCurrentOutline(let id):
            setCurrentOutline(id: id, in: viewModel)

        case .setToolOptions(let color, let size, let tool):
            setTool(color: color, size: size, tool: tool, in: viewModel)

        case .setSidebarEditingEnabled(let isEnabled):
            setSidebar(editing: isEnabled, in: viewModel)

        case .removeSelectedAnnotations:
            removeSelectedAnnotations(in: viewModel)

        case .selectAnnotationDuringEditing(let key):
            selectDuringEditing(key: key, in: viewModel)

        case .deselectAnnotationDuringEditing(let key):
            deselectDuringEditing(key: key, in: viewModel)

        case .changeFilter(let filter):
            set(filter: filter, in: viewModel)

        case .setSettings(let settings):
            set(settings: settings, in: viewModel)

        case .userInterfaceStyleChanged(let userInterface):
            userInterfaceChanged(interfaceStyle: userInterface, in: viewModel)

        case .resetZoom:
            update(viewModel: viewModel) { state in
                state.changes = .zoomReset
            }

        case .changeIdleTimerDisabled(let disabled):
            if disabled {
                idleTimerController.startCustomIdleTimer()
            } else {
                idleTimerController.stopCustomIdleTimer()
            }

        case .setSelectedTextParams(let params):
            update(viewModel: viewModel) { state in
                state.selectedTextParams = params
            }

        case .createAnnotationFromSelection(let type):
            saveAnnotationFromSelection(type: type, in: viewModel)

        case .parseOutline(let data):
            parse(outline: data, viewModel: viewModel)
        }
    }

    private func searchDocument(term: String, viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        if !term.isEmpty {
            update(viewModel: viewModel) { state in
                state.documentSearchTerm = term
            }
            return
        }

        update(viewModel: viewModel) { state in
            state.documentSearchTerm = nil
            state.documentSearchResults = []
            state.changes = .searchResults
        }
    }

    private func processDocumentSearchResults(data: [String: Any], viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        guard let params = data["params"] as? [String: Any], let snippets = params["snippets"] as? [String], let term = viewModel.state.documentSearchTerm else {
            update(viewModel: viewModel) { state in
                state.changes = .searchResults
            }
            return
        }

        let results = snippets.map({ snippet in
            let nsRange: NSRange
            if let range = snippet.range(of: term, options: .caseInsensitive) {
                nsRange = NSRange(range, in: snippet)
            } else {
                nsRange = .init()
            }
            return DocumentSearchResult(snippet: snippet, highlightRange: nsRange)
        })
        update(viewModel: viewModel) { state in
            state.documentSearchResults = results
            state.changes = .searchResults
        }
    }

    private func parse(outline data: [String: Any], viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        guard let params = data["params"] as? [String: Any], let outline = params["outline"] as? [[String: Any]] else { return }
        var outlines: [HtmlEpubReaderState.Outline] = []
        for item in outline {
            guard let outline = parseOutline(from: item) else { continue }
            outlines.append(outline)
        }
        update(viewModel: viewModel) { state in
            state.outlines = outlines
            state.changes = .outline
        }

        func parseOutline(from data: [String: Any]) -> HtmlEpubReaderState.Outline? {
            guard let title = data["title"] as? String, let location = data["location"] as? [String: Any], let rawChildren = data["items"] as? [[String: Any]] else { return nil }
            let children = rawChildren.compactMap({ parseOutline(from: $0) })
            return HtmlEpubReaderState.Outline(id: UUID(), title: title.trimmingCharacters(in: .whitespacesAndNewlines), location: location, children: children)
        }
    }

    private func setViewStats(stats: [String: Any], in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        let outlinePath = stats["outlinePath"] as? [Int]
        let pageIndex = stats["pageIndex"] as? Int
        let pageLabel = stats["pageLabel"] as? String
        let pagesCount = stats["pagesCount"] as? Int
        let resolvedOutline = outlinePath.flatMap({ resolve(path: $0, in: viewModel.state.outlines) })
        let newPage: HtmlEpubReaderState.PageInfo? = {
            guard let pageIndex, let pageLabel else { return nil }
            return HtmlEpubReaderState.PageInfo(index: pageIndex, label: pageLabel)
        }()
        let outlineChanged = outlinePath != nil && resolvedOutline?.id != viewModel.state.currentOutline?.id
        let pageChanged = newPage != viewModel.state.currentPage || pagesCount != viewModel.state.pagesCount

        let canZoomReset = stats["canZoomReset"] as? Bool
        let canZoomResetChanged = canZoomReset != nil && canZoomReset != viewModel.state.canZoomReset

        guard outlineChanged || pageChanged || canZoomResetChanged else { return }

        update(viewModel: viewModel) { state in
            var changes: HtmlEpubReaderState.Changes = []
            if outlineChanged {
                state.currentOutline = resolvedOutline
                changes.insert(.currentOutline)
            }
            if pageChanged {
                state.currentPage = newPage
                state.pagesCount = pagesCount
                changes.insert(.pages)
            }
            if let canZoomReset, canZoomResetChanged {
                state.canZoomReset = canZoomReset
                changes.insert(.canZoomReset)
            }
            state.changes = changes
        }
    }

    private func setCurrentOutline(id: UUID, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        guard id != viewModel.state.currentOutline?.id, let outline = findOutline(id: id, in: viewModel.state.outlines) else { return }
        update(viewModel: viewModel) { state in
            state.currentOutline = outline
            state.changes = .currentOutline
        }
    }

    private func findOutline(id: UUID, in outlines: [HtmlEpubReaderState.Outline]) -> HtmlEpubReaderState.Outline? {
        for outline in outlines {
            if outline.id == id { return outline }
            if let found = findOutline(id: id, in: outline.children) { return found }
        }
        return nil
    }

    private func resolve(path: [Int], in outlines: [HtmlEpubReaderState.Outline]) -> HtmlEpubReaderState.Outline? {
        var current: HtmlEpubReaderState.Outline?
        var nodes = outlines
        for index in path {
            guard index >= 0, index < nodes.count else { return nil }
            let node = nodes[index]
            current = node
            nodes = node.children
        }
        return current
    }

    private func updateTextCache(key: String, text: String, font: UIFont, viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        update(viewModel: viewModel, notifyListeners: false) { state in
            var (cachedText, attributedTextByFont) = state.texts[key, default: (text, [:])]
            if cachedText != text {
                attributedTextByFont = [:]
            }
            attributedTextByFont[font] = htmlAttributedStringConverter.convert(text: text, baseAttributes: [.font: font])
            state.texts[key] = (text, attributedTextByFont)
        }
    }

    private func set(settings: HtmlEpubSettings, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        update(viewModel: viewModel) { state in
            if state.settings.appearance != settings.appearance {
                state.changes = .appearance
            }
            state.settings = settings
            state.changes.insert(.settings)
        }
        // Standalone reading mode uses the settings of the source document reader, which stores them.
        guard !viewModel.state.kind.isStandaloneReadingMode else { return }
        Defaults.shared.htmlEpubSettings = settings
    }

    private func userInterfaceChanged(interfaceStyle: UIUserInterfaceStyle, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        // Always update interface style so that we have current value when `automatic` is selected
        update(viewModel: viewModel) { state in
            state.interfaceStyle = interfaceStyle
        }
        guard viewModel.state.settings.appearance == .automatic else { return }
        update(viewModel: viewModel) { state in
            state.changes = .appearance
        }
    }

    private func removeAnnotation(key: String, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        if viewModel.state.selectedAnnotationKey == key {
            update(viewModel: viewModel) { state in
                _select(key: nil, didSelectInDocument: false, state: &state)
                clearAnnotationPopover(notify: true, state: &state)
            }
        }
        remove(keys: [key], in: viewModel)
    }

    private func removeSelectedAnnotations(in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        guard !viewModel.state.selectedAnnotationsDuringEditing.isEmpty else { return }
        let keys = viewModel.state.selectedAnnotationsDuringEditing

        update(viewModel: viewModel) { state in
            state.deletionEnabled = false
            state.selectedAnnotationsDuringEditing = []
            state.changes = .sidebarEditingSelection
        }

        remove(keys: Array(keys), in: viewModel)
    }

    private func setSidebar(editing enabled: Bool, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        update(viewModel: viewModel) { state in
            state.sidebarEditingEnabled = enabled
            state.changes = .sidebarEditing

            if enabled {
                // Deselect selected annotation before editing
                _select(key: nil, didSelectInDocument: false, state: &state)
            } else {
                // Deselect selected annotations during editing
                state.selectedAnnotationsDuringEditing = []
                state.deletionEnabled = false
            }
        }
    }

    private func selectDuringEditing(key: String, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        guard let annotation = viewModel.state.annotation(for: key) else { return }

        let annotationDeletable = annotation.editability(currentUserId: viewModel.state.userId, library: viewModel.state.library) != .notEditable

        update(viewModel: viewModel) { state in
            if state.selectedAnnotationsDuringEditing.isEmpty {
                state.deletionEnabled = annotationDeletable
            } else {
                state.deletionEnabled = state.deletionEnabled && annotationDeletable
            }

            state.selectedAnnotationsDuringEditing.insert(key)
            state.changes = .sidebarEditingSelection
        }
    }

    private func deselectDuringEditing(key: String, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        update(viewModel: viewModel) { state in
            state.selectedAnnotationsDuringEditing.remove(key)

            if state.selectedAnnotationsDuringEditing.isEmpty {
                if state.deletionEnabled {
                    state.deletionEnabled = false
                    state.changes = .sidebarEditingSelection
                }
            } else {
                // Check whether deletion state changed after removing this annotation
                let deletionEnabled = selectedAnnotationsDeletable(selected: state.selectedAnnotationsDuringEditing, in: viewModel)
                if state.deletionEnabled != deletionEnabled {
                    state.deletionEnabled = deletionEnabled
                    state.changes = .sidebarEditingSelection
                }
            }
        }

        func selectedAnnotationsDeletable(selected: Set<String>, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) -> Bool {
            return !selected.contains(where: { key in
                guard let annotation = viewModel.state.annotation(for: key) else { return false }
                return annotation.editability(currentUserId: viewModel.state.userId, library: viewModel.state.library) == .notEditable
            })
        }
    }

    private func setTool(color: String?, size: CGFloat?, tool: AnnotationTool, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        update(viewModel: viewModel) { state in
            state.toolColors[tool] = color.flatMap({ UIColor(hex: $0) })
            state.changes = .toolColor
        }
    }

    private func setViewState(params: [String: Any], in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        guard let state = params["state"] as? [String: Any] else {
            DDLogError("HtmlEpubReaderActionHandler: invalid params - \(params)")
            return
        }

        // Standalone reading mode is a different view of a document which has its own reader, and that reader owns the
        // reading position. Its stored page is a page index, which it refuses to reopen if anything else is stored
        // there, so neither page nor scale are written here.
        guard !viewModel.state.kind.isStandaloneReadingMode else { return }

        if let scale = state["scale"] as? Double {
            let readerScale = scale == 1 ? nil : scale
            if readerScale != viewModel.state.scale {
                let request = SetReaderScaleDbRequest(key: viewModel.state.key, libraryId: viewModel.state.library.identifier, scale: readerScale)
                perform(request: request) { [weak self, weak viewModel] error in
                    guard let self, let viewModel else { return }
                    if let error {
                        DDLogError("HtmlEpubReaderActionHandler: can't store reader scale - \(error)")
                    } else {
                        update(viewModel: viewModel, notifyListeners: false) { state in
                            state.scale = readerScale
                        }
                    }
                }
            }
        }

        let page: String
        if let scrollPercent = state["scrollYPercent"] as? Double {
            page = "\(Decimal(scrollPercent).rounded(to: 1))"
        } else if let cfi = state["cfi"] as? String {
            page = cfi
        } else {
            return
        }

        lastReadWatcher.submitAfterDelay(key: viewModel.state.key, libraryId: viewModel.state.library.identifier, date: Date())

        let request = StorePageForItemDbRequest(key: viewModel.state.key, libraryId: viewModel.state.library.identifier, page: page)
        perform(request: request) { error in
            guard let error else { return }
            // TODO: - handle error
            DDLogError("HtmlEpubReaderActionHandler: can't store page - \(error)")
        }
    }

    private func remove(keys: [String], in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        DDLogInfo("HtmlEpubReaderActionHandler: annotations deleted - keys=\(keys)")

        guard !keys.isEmpty else { return }

        // Remember the keys, so that a save which was already scheduled in the document can't recreate a deleted annotation.
        update(viewModel: viewModel, notifyListeners: false) { state in
            state.ignoredAnnotationKeys.formUnion(keys)
        }

        let request = MarkObjectsAsDeletedDbRequest<RItem>(keys: keys, libraryId: viewModel.state.library.identifier)
        perform(request: request) { [weak self, weak viewModel] error in
            guard let self, let error, let viewModel else { return }

            DDLogError("HtmlEpubReaderActionHandler: can't remove annotations \(keys) - \(error)")

            update(viewModel: viewModel) { state in
                state.error = .cantDeleteAnnotation
            }
        }
    }

    private func set(
        type: AnnotationType,
        color: String,
        lineWidth: CGFloat,
        highlightText: NSAttributedString,
        highlightFont: UIFont,
        key: String,
        viewModel: ViewModel<HtmlEpubReaderActionHandler>
    ) {
        let text = htmlAttributedStringConverter.convert(attributedString: highlightText)
        let values = [
            KeyBaseKeyPair(key: FieldKeys.Item.Annotation.type, baseKey: nil): type.rawValue,
            KeyBaseKeyPair(key: FieldKeys.Item.Annotation.text, baseKey: nil): text,
            KeyBaseKeyPair(key: FieldKeys.Item.Annotation.color, baseKey: nil): color,
            KeyBaseKeyPair(key: FieldKeys.Item.Annotation.Position.lineWidth, baseKey: FieldKeys.Item.Annotation.position): "\(Decimal(lineWidth).rounded(to: 3))"
        ]
        let request = EditItemFieldsDbRequest(key: key, libraryId: viewModel.state.library.identifier, fieldValues: values, dateParser: dateParser)
        perform(request: request) { [weak self, weak viewModel] error in
            guard let self, let viewModel else { return }
            if let error {
                DDLogError("HtmlEpubReaderActionHandler: can't update annotation \(key) - \(error)")

                update(viewModel: viewModel) { state in
                    state.error = .cantUpdateAnnotation
                }
                return
            }
            updateTextCache(key: key, text: text, font: highlightFont, viewModel: viewModel)
        }
    }

    private func set(color: String, key: String, viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        let values = [KeyBaseKeyPair(key: FieldKeys.Item.Annotation.color, baseKey: nil): color]
        let request = EditItemFieldsDbRequest(key: key, libraryId: viewModel.state.library.identifier, fieldValues: values, dateParser: dateParser)
        self.perform(request: request) { [weak self, weak viewModel] error in
            guard let error, let self, let viewModel else { return }

            DDLogError("HtmlEpubReaderActionHandler: can't set color \(key) - \(error)")

            update(viewModel: viewModel) { state in
                state.error = .cantUpdateAnnotation
            }
        }
    }

    private func set(comment: NSAttributedString, key: String, viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        let htmlComment = htmlAttributedStringConverter.convert(attributedString: comment)

        update(viewModel: viewModel) { state in
            state.comments[key] = comment
        }

        let values = [KeyBaseKeyPair(key: FieldKeys.Item.Annotation.comment, baseKey: nil): htmlComment]
        let request = EditItemFieldsDbRequest(key: key, libraryId: viewModel.state.library.identifier, fieldValues: values, dateParser: dateParser)
        perform(request: request) { [weak self] error in
            guard let self, let error else { return }

            DDLogError("HtmlEpubReaderActionHandler: can't set comment \(key) - \(error)")

            update(viewModel: viewModel) { state in
                state.error = .cantUpdateAnnotation
            }
        }
    }

    private func toggle(tool: AnnotationTool, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        update(viewModel: viewModel) { state in
            if state.activeTool == tool {
                state.activeTool = nil
            } else {
                state.activeTool = tool
            }
            state.changes = .activeTool
        }
    }

    private func set(tags: [Tag], to key: String, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        let request = EditTagsForItemDbRequest(key: key, libraryId: viewModel.state.library.identifier, tags: tags)
        perform(request: request) { [weak self, weak viewModel] error in
            guard let error, let self, let viewModel else { return }

            DDLogError("HtmlEpubReaderActionHandler: can't set tags \(key) - \(error)")

            update(viewModel: viewModel) { state in
                state.error = .cantUpdateAnnotation
            }
        }
    }

    /// Clears the stored annotation popover. `notify` adds the `popover` change, so that the popover is dismissed, which isn't needed when UIKit
    /// has already dismissed it.
    private func clearAnnotationPopover(notify: Bool, state: inout HtmlEpubReaderState) {
        guard state.annotationPopoverKey != nil || state.annotationPopoverRect != nil else { return }
        state.annotationPopoverKey = nil
        state.annotationPopoverRect = nil
        if notify {
            state.changes.insert(.popover)
        }
    }

    private func _select(key: String?, didSelectInDocument: Bool, state: inout HtmlEpubReaderState) {
        guard key != state.selectedAnnotationKey else { return }

        if let existing = state.selectedAnnotationKey {
            add(updatedAnnotationKey: existing, state: &state)
            if state.selectedAnnotationCommentActive {
                state.selectedAnnotationCommentActive = false
                state.changes.insert(.activeComment)
            }
        }

        state.changes.insert(.selection)

        guard let key else {
            state.selectedAnnotationKey = nil
            return
        }

        state.selectedAnnotationKey = key
        if !didSelectInDocument {
            state.focusDocumentKey = key
        } else {
            state.focusSidebarKey = key
        }
        add(updatedAnnotationKey: key, state: &state)

        func add(updatedAnnotationKey key: String, state: inout HtmlEpubReaderState) {
            if state.annotation(for: key) != nil {
                var updatedAnnotationKeys = state.updatedAnnotationKeys ?? []
                updatedAnnotationKeys.append(key)
                state.updatedAnnotationKeys = updatedAnnotationKeys
            }
        }
    }

    private func set(filter: AnnotationsFilter?, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        guard filter != viewModel.state.annotationFilter else { return }
        filterAnnotations(with: viewModel.state.annotationSearchTerm, filter: filter, in: viewModel)
    }

    private func searchAnnotations(for term: String, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        let trimmedTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTerm = trimmedTerm.isEmpty ? nil : trimmedTerm
        guard newTerm != viewModel.state.annotationSearchTerm else { return }
        filterAnnotations(with: newTerm, filter: viewModel.state.annotationFilter, in: viewModel)
    }

    /// Filters annotations based on given term and filer parameters.
    /// - parameter term: Term to filter annotations.
    /// - parameter viewModel: ViewModel.
    private func filterAnnotations(with term: String?, filter: AnnotationsFilter?, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        if term == nil && filter == nil {
            guard let snapshot = viewModel.state.snapshotKeys else { return }

            // TODO: - Unhide document annotations

            update(viewModel: viewModel) { state in
                state.snapshotKeys = nil
                state.sortedKeys = snapshot
                state.changes = .annotations

                if state.annotationFilter != nil {
                    state.changes.insert(.filter)
                }

                state.annotationSearchTerm = nil
                state.annotationFilter = nil
            }
            return
        }

        let snapshot = viewModel.state.unfilteredKeys
        let filteredKeys = filteredKeys(from: snapshot, term: term, filter: filter, state: viewModel.state)

        // TODO: - Hide document annotations

        update(viewModel: viewModel) { state in
            if state.snapshotKeys == nil {
                state.snapshotKeys = state.sortedKeys
            }
            state.sortedKeys = filteredKeys
            state.changes = .annotations

            if filter != state.annotationFilter {
                state.changes.insert(.filter)
            }

            state.annotationSearchTerm = term
            state.annotationFilter = filter
        }
    }

    /// Rebuilds the sidebar keys from `databaseAnnotations` and applies the current search and filter to them.
    private func updateSortedKeys(in state: inout HtmlEpubReaderState) {
        var keys: [String] = []
        var colors: Set<String> = []
        var hasTags = false
        if let databaseAnnotations = state.databaseAnnotations {
            for item in databaseAnnotations {
                guard let annotation = HtmlEpubDatabaseAnnotation(item: item), isValid(annotation: annotation, kind: state.kind) else { continue }
                keys.append(item.key)
                // Colors and tags are read only until one tag or two colors are found.
                if !hasTags && colors.count < 2 {
                    hasTags = !annotation.tags.isEmpty
                    colors.insert(annotation.color)
                }
            }
        }
        state.isFilterAvailable = keys.count > 1 && (hasTags || colors.count > 1)
        if state.snapshotKeys == nil {
            state.sortedKeys = keys
        } else {
            state.snapshotKeys = keys
            state.sortedKeys = filteredKeys(from: keys, term: state.annotationSearchTerm, filter: state.annotationFilter, state: state)
        }

        /// Annotations which the reader can't anchor, or can't show, are not listed.
        func isValid(annotation: HtmlEpubDatabaseAnnotation, kind: HtmlEpubReaderState.Kind) -> Bool {
            guard kind.supports(annotationType: annotation.type), !annotation.sortIndex.isEmpty else { return false }
            return !annotation.item.rects.isEmpty || annotation.item.fields.contains(where: { $0.baseKey == FieldKeys.Item.Annotation.position })
        }
    }

    private func filteredKeys(from snapshot: [String], term: String?, filter: AnnotationsFilter?, state: HtmlEpubReaderState) -> [String] {
        if term == nil && filter == nil {
            return snapshot
        }
        return snapshot.filter({ key in
            guard let annotation = state.annotation(for: key) else { return false }
            return annotation.matches(term: term, filter: filter, displayName: "", username: state.username)
        })
    }

    private func saveAnnotationFromSelection(type: AnnotationType, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        guard let textParams = viewModel.state.selectedTextParams?["annotation"] as? [String: Any], let params = params(fromTextParams: textParams, type: type) else {
            return
        }
        let annotations = parse(annotations: [params], in: viewModel)
        update(viewModel: viewModel) { state in
            state.selectedTextParams = nil
            state.documentUpdate = HtmlEpubReaderState.DocumentUpdate(deletions: [], insertions: [params], modifications: [])
        }
        createDatabaseAnnotations(annotations: annotations, in: viewModel)

        func params(fromTextParams textParams: [String: Any], type: AnnotationType) -> [String: Any]? {
            let color: String
            switch type {
            case .highlight:
                color = viewModel.state.toolColors[.highlight]?.hexString ?? Defaults.shared.highlightColorHex

            case .underline:
                color = viewModel.state.toolColors[.underline]?.hexString ?? Defaults.shared.underlineColorHex

            case .freeText, .image, .ink, .note:
                return nil
            }

            let date = Date()
            var params: [String: Any] = textParams
            params["id"] = KeyGenerator.newKey
            params["type"] = type.rawValue
            params["color"] = color
            params["dateModified"] = DateFormatter.iso8601WithFractionalSeconds.string(from: date)
            params["dateCreated"] = DateFormatter.iso8601WithFractionalSeconds.string(from: date)
            params["tags"] = []
            params["pageLabel"] = textParams["pageLabel"] ?? ""
            params["comment"] = ""
            return params
        }
    }

    private func saveAnnotations(params: [String: Any], in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        guard let rawAnnotations = params["annotations"] as? [[String: Any]], !rawAnnotations.isEmpty else {
            DDLogError("HtmlEpubReaderActionHandler: annotations missing or empty - \(params["annotations"] ?? [])")
            return
        }

        let storedAnnotations = rawAnnotations.filter({ shouldStore(rawAnnotation: $0, in: viewModel) })

        guard !storedAnnotations.isEmpty else { return }

        let annotations = parse(annotations: storedAnnotations, in: viewModel)

        guard !annotations.isEmpty else {
            DDLogError("HtmlEpubReaderActionHandler: could not parse annotations")
            return
        }

        // Disable annotation tool & select annotation
        if let annotation = annotations.first(where: { $0.type == .note }) {
            update(viewModel: viewModel) { state in
                state.activeTool = nil
                state.changes = .activeTool
                _select(key: annotation.key, didSelectInDocument: true, state: &state)
            }
        }

        createDatabaseAnnotations(annotations: annotations, in: viewModel)
    }

    /// Decides whether an annotation saved by the document should be stored in the database. The document saves annotations with a delay, so its saves can arrive at any time, even for annotations
    /// which are already deleted, or which shouldn't be stored at all.
    private func shouldStore(rawAnnotation: [String: Any], in viewModel: ViewModel<HtmlEpubReaderActionHandler>) -> Bool {
        guard let key = rawAnnotation["id"] as? String else { return false }

        if viewModel.state.ignoredAnnotationKeys.contains(key) {
            DDLogInfo("HtmlEpubReaderActionHandler: ignoring save of annotation \(key)")
            return false
        }

        // The annotation of an active read aloud highlight session is stored when the session ends. Its saves can arrive before the reader reports its key, so any annotation which is not stored yet
        // is treated as the session annotation - it's the only annotation which can be created in the document during a session.
        if viewModel.state.isReadAloudAnnotationSessionActive && viewModel.state.annotation(for: key) == nil {
            DDLogInfo("HtmlEpubReaderActionHandler: ignoring save of read aloud session annotation \(key)")
            return false
        }

        return true
    }

    private func startReadAloudAnnotationSession(in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        DDLogInfo("HtmlEpubReaderActionHandler: read aloud annotation session started")
        update(viewModel: viewModel, notifyListeners: false) { state in
            state.isReadAloudAnnotationSessionActive = true
        }
    }

    private func endReadAloudAnnotationSession(annotation: [String: Any]?, key: String?, in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        DDLogInfo("HtmlEpubReaderActionHandler: read aloud annotation session ended; store=\(annotation != nil); key=\(key ?? "nil")")
        update(viewModel: viewModel, notifyListeners: false) { state in
            state.isReadAloudAnnotationSessionActive = false
            // The document can still save the session annotation after the session ended (it saves with a delay), it's already stored (or discarded) at that point.
            if let key {
                state.ignoredAnnotationKeys.insert(key)
            }
        }

        guard let annotation else { return }

        let annotations = parse(annotations: [annotation], in: viewModel)

        guard !annotations.isEmpty else {
            DDLogError("HtmlEpubReaderActionHandler: could not parse read aloud session annotation")
            return
        }

        createDatabaseAnnotations(annotations: annotations, in: viewModel)
    }

    private func createDatabaseAnnotations(annotations: [HtmlEpubAnnotation], in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        let keys = annotations.map({ $0.key })
        beginDocumentWrites(keys: keys)
        let request = CreateOrEditHtmlEpubAnnotationsDbRequest(
            attachmentKey: viewModel.state.key,
            libraryId: viewModel.state.library.identifier,
            annotations: annotations,
            userId: viewModel.state.userId,
            schemaController: schemaController
        )
        perform(request: request) { [weak self, weak viewModel] error in
            guard let self, let error, let viewModel else { return }

            DDLogError("HtmlEpubReaderActionHandler: could not store annotations - \(error)")

            update(viewModel: viewModel) { state in
                state.error = .cantAddAnnotations
            }
        }
        finishDocumentWrites(keys: keys)
    }

    // MARK: - Pending document writes

    /// Marks annotations saved by the document, whose changes will be written to the database.
    private func beginDocumentWrites(keys: [String]) {
        for key in keys {
            pendingDocumentWriteCountByKey[key, default: 0] += 1
        }
    }

    /// Marks database writes of document saves as done, once they were enqueued. Database requests are performed serially on `backgroundQueue`,
    /// so they are written once a block enqueued after them runs.
    private func finishDocumentWrites(keys: [String]) {
        guard !keys.isEmpty else { return }
        // Database writes run serially on `backgroundQueue`, so this block runs only after the writes enqueued before it are done. The count is
        // main thread state, so it's updated back on main.
        backgroundQueue.async { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for key in keys {
                    let count = (pendingDocumentWriteCountByKey[key] ?? 0) - 1
                    pendingDocumentWriteCountByKey[key] = count > 0 ? count : nil
                }
            }
        }
    }

    private func hasPendingDocumentWrites(key: String) -> Bool {
        return pendingDocumentWriteCountByKey[key] != nil
    }

    /// Parses annotations saved by the document. An annotation which already exists keeps its author, any other one was just created by the current user.
    private func parse(annotations: [[String: Any]], in viewModel: ViewModel<HtmlEpubReaderActionHandler>) -> [HtmlEpubAnnotation] {
        return annotations.compactMap { data -> HtmlEpubAnnotation? in
            guard let id = data["id"] as? String,
                  let dateAdded = (data["dateCreated"] as? String).flatMap({ DateFormatter.iso8601WithFractionalSeconds.date(from: $0) }),
                  let dateModified = (data["dateModified"] as? String).flatMap({ DateFormatter.iso8601WithFractionalSeconds.date(from: $0) }),
                  let color = data["color"] as? String,
                  let comment = data["comment"] as? String,
                  let pageLabel = data["pageLabel"] as? String,
                  let position = data["position"] as? [String: Any],
                  let sortIndex = data["sortIndex"] as? String,
                  let text = data["text"] as? String,
                  let type = (data["type"] as? String).flatMap(AnnotationType.init),
                  let rawTags = data["tags"] as? [[String: Any]]
            else { return nil }
            let tags = rawTags.compactMap({ data -> Tag? in
                guard let name = data["name"] as? String,
                      let color = data["color"] as? String
                else { return nil }
                return Tag(name: name, color: color)
            })
            let existing = viewModel.state.annotation(for: id)
            return HtmlEpubAnnotation(
                key: id,
                type: type,
                pageLabel: pageLabel,
                position: position,
                author: existing?.author ?? viewModel.state.username,
                isAuthor: existing?.isAuthor(currentUserId: viewModel.state.userId) ?? true,
                color: color,
                comment: comment,
                text: text,
                sortIndex: sortIndex,
                dateAdded: dateAdded,
                dateModified: dateModified,
                tags: tags,
                onlyTextOrComment: (data["onlyTextOrComment"] as? Bool) ?? false
            )
        }
    }

    private func initialise(in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        guard let readerURL = viewModel.state.readerURL else {
            DDLogError("HtmlEpubReaderActionHandler: reader URL missing")
            return
        }

        // Create temporary directory where both reader files and document file live so that the reader can access everything.

        do {
            // Copy reader files to temporary directory
            let readerFiles: [File] = try fileStorage.contentsOfDirectory(at: Files.file(from: readerURL))
            for file in readerFiles {
                try fileStorage.copy(from: file, to: viewModel.state.readerDirectory.copy(withName: file.name, ext: file.ext))
            }
            // Copy document files (in case of snapshot there can be multiple files) to temporary sub-directory. In
            // standalone reading mode the web view displays the structured text instead of the document, so there is
            // nothing for it to read and the document (a whole PDF) isn't copied.
            if !viewModel.state.kind.isStandaloneReadingMode {
                let documentFiles: [File] = try fileStorage.contentsOfDirectory(at: viewModel.state.originalFile.directory)
                for file in documentFiles {
                    try fileStorage.copy(from: file, to: viewModel.state.documentFile.copy(withName: file.name, ext: file.ext))
                }
            }

            lastReadWatcher.submit(key: viewModel.state.key, libraryId: viewModel.state.library.identifier, date: Date())

            update(viewModel: viewModel) { state in
                state.changes.insert(.readerInitialised)
            }
        } catch let error {
            DDLogError("HtmlEpubReaderActionHandler: can't initialise reader - \(error)")
        }
    }

    private func deinitialise(in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        lastReadWatcher.submit(key: viewModel.state.key, libraryId: viewModel.state.library.identifier, date: Date())
        try? fileStorage.remove(viewModel.state.readerDirectory)
    }

    private func load(in viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        do {
            let startTime = CFAbsoluteTimeGetCurrent()

            guard let (item, annotationItems, rawPage, lastReadAloudPosition) = loadItemAnnotationsAndPage(in: viewModel) else { return }

            if checkWhetherMd5Changed(forItem: item, andUpdateViewModel: viewModel) {
                return
            }

            let processAnnotationsStartTime = CFAbsoluteTimeGetCurrent()
            // Frozen, so that annotations in state keep their values until a database change is processed.
            let databaseAnnotations = annotationItems.freeze()
            let (annotationCount, json) = processAnnotations(items: databaseAnnotations)
            // A preselected annotation which doesn't exist or can't be shown (e.g. an image annotation selected in the PDF reader which opened standalone
            // reading mode) can't be navigated to, so the document opens where it would without it.
            let selectedAnnotationKey = viewModel.state.selectedAnnotationKey.flatMap { key in
                databaseAnnotations.filter(.key(key)).first
                    .flatMap({ HtmlEpubDatabaseAnnotation(item: $0) })
                    .flatMap({ viewModel.state.kind.supports(annotationType: $0.type) ? key : nil })
            }
            let documentDataStartTime = CFAbsoluteTimeGetCurrent()
            let documentData: HtmlEpubReaderState.DocumentData
            switch viewModel.state.kind {
            case .document:
                let (type, page) = try loadTypeAndPage(from: viewModel.state.documentFile, rawPage: rawPage)
                documentData = HtmlEpubReaderState.DocumentData(
                    type: type,
                    sourceType: nil,
                    url: viewModel.state.documentFile.createUrl(),
                    annotationsJson: json,
                    page: page,
                    initialPageIndex: nil,
                    scale: item.readerScale ?? 1,
                    selectedAnnotationKey: selectedAnnotationKey
                )

            case .standaloneReadingMode(let sourceType):
                // The structured document text pack is the document, handed over separately once it's extracted, so
                // there is no url and no stored page - the reader of the source document owns the reading position.
                documentData = HtmlEpubReaderState.DocumentData(
                    type: "sdt",
                    sourceType: sourceType,
                    url: nil,
                    annotationsJson: json,
                    page: nil,
                    initialPageIndex: viewModel.state.initialPageIndex,
                    scale: 1,
                    selectedAnnotationKey: selectedAnnotationKey
                )
            }

            let (library, libraryToken) = try viewModel.state.library.identifier.observe(in: dbStorage, changes: { [weak self, weak viewModel] library in
                guard let self, let viewModel else { return }
                observe(library: library, viewModel: viewModel, handler: self)
            })
            let itemToken = observe(item: item, viewModel: viewModel)
            let annotationsToken = observe(items: annotationItems, viewModel: viewModel)

            let endTime = CFAbsoluteTimeGetCurrent()

            update(viewModel: viewModel) { state in
                state.databaseAnnotations = databaseAnnotations
                updateSortedKeys(in: &state)
                state.library = library
                state.documentData = documentData
                state.lastReadAloudPosition = lastReadAloudPosition
                state.scale = item.readerScale
                state.itemToken = itemToken
                state.annotationsToken = annotationsToken
                state.libraryToken = libraryToken
                state.selectedAnnotationKey = selectedAnnotationKey
                state.focusSidebarKey = selectedAnnotationKey
                state.changes = [.annotations, .lastReadAloudPosition]
            }

            DDLogInfo("HtmlEpubReaderActionHandler: loaded \(documentData.type) document with \(annotationCount) annotations")
            var timeLog = "HtmlEpubReaderActionHandler: total time \(endTime - startTime)"
            timeLog += ", initial loading: \(processAnnotationsStartTime - startTime)"
            timeLog += ", process annotations: \(documentDataStartTime - processAnnotationsStartTime)"
            timeLog += ", document data and observing: \(endTime - documentDataStartTime)"
            DDLogInfo(DDLogMessageFormat(stringLiteral: timeLog))
        } catch let error {
            DDLogError("HtmlEpubReaderActionHandler: could not load document - \(error)")
        }

        func loadItemAnnotationsAndPage(in viewModel: ViewModel<HtmlEpubReaderActionHandler>) -> (RItem, Results<RItem>, String, ReadAloudResumePosition?)? {
            do {
                let defaultPageValue = defaultPageValue(forExt: viewModel.state.documentFile.ext.lowercased())
                let itemRequest = ReadItemDbRequest(libraryId: viewModel.state.library.identifier, key: viewModel.state.key)
                let item = try dbStorage.perform(request: itemRequest, on: .main)
                let documentDataRequest = ReadDocumentDataDbRequest(attachmentKey: viewModel.state.key, libraryId: viewModel.state.library.identifier, defaultPageValue: defaultPageValue)
                let documentData = try dbStorage.perform(request: documentDataRequest, on: .main)
                let annotationsRequest = ReadAnnotationsDbRequest(attachmentKey: viewModel.state.key, libraryId: viewModel.state.library.identifier, page: nil)
                let items = try dbStorage.perform(request: annotationsRequest, on: .main)
                return (item, items, documentData.page, documentData.lastReadAloudPosition)
            } catch let error {
                DDLogError("HtmlEpubReaderActionHandler: can't load annotations - \(error)")
                return nil
            }
            
            func defaultPageValue(forExt ext: String) -> String {
                switch ext {
                case "epub":
                    return "_start"

                case "html", "htm":
                    return "0"

                default:
                    return ""
                }
            }
        }

        func processAnnotations(items: Results<RItem>) -> (Int, String) {
            var jsons: [[String: Any]] = []
            for item in items {
                guard let annotation = HtmlEpubDatabaseAnnotation(item: item), let json = annotation.json(currentUserId: viewModel.state.userId) else { continue }
                jsons.append(json)
            }
            let jsonString = WebViewEncoder.encodeAsJSONForJavascript(jsons)
            return (jsons.count, jsonString)
        }

        func loadTypeAndPage(from file: File, rawPage: String) throws -> (String, HtmlEpubReaderState.DocumentData.Page?) {
            switch viewModel.state.documentFile.ext.lowercased() {
            case "epub":
                return ("epub", .epub(cfi: rawPage))

            case "html", "htm":
                if let scrollYPercent = Double(rawPage) {
                    return ("snapshot", .html(scrollYPercent: scrollYPercent))
                } else {
                    DDLogError("HtmlEPubReaderActionHandler: incompatible lastIndexPage stored for \(viewModel.state.key) - \(rawPage)")
                    return ("snapshot", nil)
                }

            default:
                throw HtmlEpubReaderState.Error.incompatibleDocument
            }
        }

        func observe(library: Library, viewModel: ViewModel<HtmlEpubReaderActionHandler>, handler: HtmlEpubReaderActionHandler) {
            handler.update(viewModel: viewModel) { state in
                if !library.metadataEditable {
                    if state.selectedAnnotationKey != nil {
                        state.selectedAnnotationKey = nil
                        state.changes = [.selection]
                    }
                    if state.activeTool != nil {
                        state.activeTool = nil
                        state.changes.insert(.activeTool)
                    }
                }
                state.library = library
                state.changes.insert(.library)
            }
        }

        func observe(items: Results<RItem>, viewModel: ViewModel<HtmlEpubReaderActionHandler>) -> NotificationToken {
            return items.observe(keyPaths: RItem.observableKeypathsForAnnotations) { [weak self, weak viewModel] change in
                guard let self, let viewModel else { return }
                switch change {
                case .update(let objects, let deletions, let insertions, let modifications):
                    update(objects: objects, deletions: deletions, insertions: insertions, modifications: modifications, viewModel: viewModel)

                case .error, .initial:
                    break
                }
            }
        }

        func observe(item: RItem, viewModel: ViewModel<HtmlEpubReaderActionHandler>) -> NotificationToken {
            return item.observe(keyPaths: ["fields"], on: .main) { [weak self, weak viewModel] (change: ObjectChange<RItem>) in
                guard let self, let viewModel else { return }
                switch change {
                case .change(let item, _):
                    checkWhetherMd5Changed(forItem: item, andUpdateViewModel: viewModel)

                case .deleted, .error:
                    break
                }
            }
        }
    }

    @discardableResult
    private func checkWhetherMd5Changed(forItem item: RItem, andUpdateViewModel viewModel: ViewModel<HtmlEpubReaderActionHandler>) -> Bool {
        guard let md5 = cachedMD5(from: viewModel.state.originalFile.createUrl(), using: fileStorage.fileManager), !item.backendMd5.isEmpty, item.backendMd5 != md5 else { return false }
        update(viewModel: viewModel) { state in
            state.changes = .md5
        }
        return true
    }

    private func update(objects: Results<RItem>, deletions: [Int], insertions: [Int], modifications: [Int], viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        guard let databaseAnnotations = viewModel.state.databaseAnnotations else { return }
        // Frozen, so that annotations in state keep their values until the next database change is processed.
        let objects = objects.freeze()
        var texts = viewModel.state.texts
        var comments = viewModel.state.comments
        var selectionDeleted = false
        var popoverWasInserted = false
        // Update database keys based on realm notification
        var updatedKeys: [String] = []
        // Collect modified, deleted and inserted annotations to update the `Document`
        var updatedPdfAnnotations: [[String: Any]] = []
        var deletedPdfAnnotations: [String] = []
        var insertedPdfAnnotations: [[String: Any]] = []

        // Check which annotations changed and update Html/Epub
        // Modifications are indexed by the previously observed items
        for index in modifications {
            if index >= databaseAnnotations.count {
                DDLogWarn(
                    "HtmlEpubReaderActionHandler: tried modifying index out of bounds! count=\(databaseAnnotations.count); index=\(index); deletions=\(deletions); insertions=\(insertions); modifications=\(modifications)"
                )
                continue
            }

            let oldItem = databaseAnnotations[index]
            let key = oldItem.key
            // Responses to local changes being synced don't change what the document shows.
            guard let item = objects.filter(.key(key)).first, item.changeType != .syncResponse, let annotation = HtmlEpubDatabaseAnnotation(item: item) else { continue }
            // User changes saved by the document are written while the document is already ahead of the database, so they are not sent back to it.
            // Other user changes (e.g. made in the sidebar or the annotation popover) are written directly to the database, so they are sent.
            let isWrittenFromDocument = item.changeType == .user && hasPendingDocumentWrites(key: key)

            if canUpdate(key: key, item: item, oldItem: oldItem, viewModel: viewModel) {
                updatedKeys.append(key)
                // Unlike in the PDF reader, changes saved by the document update the cache too, as it's not updated when the document saves them.
                updateTextAndCommentCacheIfNeeded(annotation: annotation, oldAnnotation: HtmlEpubDatabaseAnnotation(item: oldItem), isRemoteChange: item.changeType == .sync)
            }

            guard !isWrittenFromDocument, let json = annotation.json(currentUserId: viewModel.state.userId) else { continue }
            updatedPdfAnnotations.append(json)
        }

        var shouldCancelUpdate = false

        // Find Html/Epub annotations to be removed from document
        // Deletions are indexed by the previously observed items
        for index in deletions.reversed() {
            if index >= databaseAnnotations.count {
                DDLogWarn(
                    "HtmlEpubReaderActionHandler: tried removing index out of bounds! count=\(databaseAnnotations.count); index=\(index); deletions=\(deletions); insertions=\(insertions); modifications=\(modifications)"
                )
                shouldCancelUpdate = true
                break
            }

            let key = databaseAnnotations[index].key
            deletedPdfAnnotations.append(key)

            if viewModel.state.selectedAnnotationKey == key {
                DDLogInfo("HtmlEpubReaderActionHandler: deleted selected annotation")
                selectionDeleted = true
            }
        }

        if shouldCancelUpdate {
            return
        }

        // Create annotations which need to be added to Html/Epub
        // Insertions are indexed by the currently observed items
        for index in insertions {
            if index >= objects.count {
                DDLogWarn(
                    "HtmlEpubReaderActionHandler: tried inserting index out of bounds! count=\(objects.count); index=\(index); deletions=\(deletions); insertions=\(insertions); modifications=\(modifications)"
                )
                shouldCancelUpdate = true
                break
            }

            let item = objects[index]

            // Changes are mapped through the observed items, not the listed keys, so an annotation which can't be shown is just skipped.
            guard let annotation = HtmlEpubDatabaseAnnotation(item: item), let json = annotation.json(currentUserId: viewModel.state.userId) else {
                DDLogWarn("HtmlEpubReaderActionHandler: tried adding invalid annotation \(item.key)")
                continue
            }

            if viewModel.state.annotationPopoverKey == item.key {
                popoverWasInserted = true
            }

            // Annotations saved by the document (created in it, or stored when a read aloud session ended) are in it already. Only the document creates
            // annotations as user changes, which also covers a database change which arrives after its pending write was finished.
            guard item.changeType != .user, !hasPendingDocumentWrites(key: item.key) else { continue }
            insertedPdfAnnotations.append(json)
        }

        if shouldCancelUpdate {
            return
        }

        DDLogInfo("""
            HtmlEpubReaderActionHandler: annotations changed in database - modified \(modifications.count) (document \(updatedPdfAnnotations.count), sidebar \(updatedKeys.count)), \
            deleted \(deletedPdfAnnotations.count), inserted \(insertions.count) (document \(insertedPdfAnnotations.count))
            """)

        // Update state
        update(viewModel: viewModel) { state in
            state.databaseAnnotations = objects
            updateSortedKeys(in: &state)
            // The document saves annotations with a delay, so a save scheduled before an annotation was deleted (e.g. by sync) could recreate it.
            // An annotation which sync brought back to the database can be saved again.
            state.ignoredAnnotationKeys.formUnion(deletedPdfAnnotations)
            state.ignoredAnnotationKeys.subtract(insertions.map({ objects[$0] }).filter({ $0.changeType != .user }).map({ $0.key }))
            state.documentUpdate = HtmlEpubReaderState.DocumentUpdate(deletions: deletedPdfAnnotations, insertions: insertedPdfAnnotations, modifications: updatedPdfAnnotations)
            state.comments = comments
            state.texts = texts
            // Filter updated keys to include only keys that are actually available in `sortedKeys`. If filter/search is turned on and an item is edited so that it disappears from the filter/search,
            // `updatedKeys` will try to update it while the key will be deleted from data source at the same time.
            state.updatedAnnotationKeys = updatedKeys.filter({ state.sortedKeys.contains($0) })
            state.changes = .annotations
            if popoverWasInserted {
                // When note annotation is inserted it also wants to show a popover, but the annotation was not stored in local state yet. So we add a `popover` change here so that the popover is shown.
                state.changes.insert(.popover)
            }

            // Update selection
            if selectionDeleted {
                _select(key: nil, didSelectInDocument: true, state: &state)
                clearAnnotationPopover(notify: true, state: &state)
            }

            // Disable sidebar editing if there are no results
            if state.unfilteredKeys.isEmpty {
                state.sidebarEditingEnabled = false
                state.changes.insert(.sidebarEditing)
            }
        }

        func updateTextAndCommentCacheIfNeeded(annotation: HtmlEpubDatabaseAnnotation, oldAnnotation: HtmlEpubDatabaseAnnotation?, isRemoteChange: Bool) {
            switch annotation.type {
            case .highlight, .underline:
                if isRemoteChange || annotation.text != oldAnnotation?.text {
                    texts[annotation.key] = annotation.text.flatMap({
                        ($0, [viewModel.state.textFont: htmlAttributedStringConverter.convert(text: $0, baseAttributes: [.font: viewModel.state.textFont])])
                    })
                }

            case .note, .image, .ink, .freeText:
                if isRemoteChange {
                    texts[annotation.key] = nil
                }
            }

            switch annotation.type {
            case .note, .highlight, .image, .underline:
                if isRemoteChange || annotation.comment != oldAnnotation?.comment {
                    comments[annotation.key] = htmlAttributedStringConverter.convert(text: annotation.comment, baseAttributes: [.font: viewModel.state.commentFont])
                }

            case .ink, .freeText:
                if isRemoteChange {
                    comments[annotation.key] = nil
                }
            }
        }

        func canUpdate(key: String, item: RItem, oldItem: RItem, viewModel: ViewModel<HtmlEpubReaderActionHandler>) -> Bool {
            // If there was a sync type change, always update item
            switch item.changeType {
            case .sync:
                // If sync happened and this item changed, always update item
                return true

            case .syncResponse:
                // This is a response to local changes being synced to backend, can be ignored
                return false

            case .user: break
            }

            // Check whether selected annotation's comment is being edited.
            guard viewModel.state.selectedAnnotationCommentActive && viewModel.state.selectedAnnotationKey == key else { return true }

            // Check whether the comment actually changed.
            let newComment = item.fields.filter(.key(FieldKeys.Item.Annotation.comment)).first?.value
            let oldComment = oldItem.fields.filter(.key(FieldKeys.Item.Annotation.comment)).first?.value
            return oldComment == newComment
        }
    }
}

extension HtmlEpubDatabaseAnnotation {
    /// Annotation in the format the reader expects.
    fileprivate func json(currentUserId: Int) -> [String: Any]? {
        var type: AnnotationType?
        var position: [String: Any] = [:]
        var text: String?
        var sortIndex: String?
        var pageLabel: String?
        var comment: String?
        var color: String?
        var unknown: [String: String] = [:]

        for field in item.fields {
            switch (field.key, field.baseKey) {
            case (_, FieldKeys.Item.Annotation.position):
                // Coerce to the type the reader expects, the same way `UpdatableObject.createAnnotationPosition` does.
                // PDF positions in particular carry a numeric `pageIndex`, which the reader can't use as a string.
                if let value = Int(field.value) {
                    position[field.key] = value
                } else if let value = Double(field.value) {
                    position[field.key] = value
                } else if let json = field.value.data(using: .utf8).flatMap({ try? JSONSerialization.jsonObject(with: $0, options: .allowFragments) }) {
                    position[field.key] = json
                } else {
                    position[field.key] = field.value
                }

            case (FieldKeys.Item.Annotation.type, nil):
                type = AnnotationType(rawValue: field.value)
                if type == nil {
                    DDLogError("HtmlEpubReaderActionHandler: invalid annotation type when creating annotation, type=\(field.value)")
                }

            case (FieldKeys.Item.Annotation.text, nil):
                text = field.value

            case (FieldKeys.Item.Annotation.sortIndex, nil):
                sortIndex = field.value

            case (FieldKeys.Item.Annotation.pageLabel, nil):
                pageLabel = field.value

            case (FieldKeys.Item.Annotation.comment, nil):
                comment = field.value

            case (FieldKeys.Item.Annotation.color, nil):
                color = field.value

            default:
                unknown[field.key] = field.value
            }
        }

        // A PDF source position (standalone reading mode) keeps its rects (and `nextPageRects` of an annotation which
        // continues on the next page) in separate lists instead of fields, so that the rest of the app and the sync can use
        // them. Annotations of HTML/EPUB documents are anchored by selectors and have no rects, so this is skipped for them.
        if !item.rects.isEmpty {
            position[FieldKeys.Item.Annotation.Position.rects] = rectArray(from: item.rects)
        }
        if !item.nextPageRects.isEmpty {
            position[FieldKeys.Item.Annotation.Position.nextPageRects] = rectArray(from: item.nextPageRects)
        }

        // Built as a plain array of arrays, the way `UpdatableObject.createAnnotationPosition` does it. Mapping the
        // Realm list directly leaves a value which can't be bridged, and serializing the annotation then throws.
        func rectArray(from rects: List<RRect>) -> [[Double]] {
            var rectArray: [[Double]] = []
            for rect in rects {
                rectArray.append([rect.minX, rect.minY, rect.maxX, rect.maxY])
            }
            return rectArray
        }

        guard let type, let sortIndex, !position.isEmpty else {
            DDLogError("HtmlEpubReaderActionHandler: can't create html/epub annotation, type=\(String(describing: type));sortIndex=\(String(describing: sortIndex));position=\(position)")
            return nil
        }

        var json: [String: Any] = [
            "id": key,
            "dateCreated": DateFormatter.iso8601WithFractionalSeconds.string(from: dateAdded),
            "dateModified": DateFormatter.iso8601WithFractionalSeconds.string(from: dateModified),
            "authorName": author,
            "type": type.rawValue,
            "text": text ?? "",
            "sortIndex": sortIndex,
            "pageLabel": pageLabel ?? "",
            "comment": comment ?? "",
            "color": color ?? "",
            "position": position,
            "tags": tags.map({ ["name": $0.name, "color": $0.color] }),
            // The reader doesn't let the user change a read-only annotation.
            "readOnly": !isAuthor(currentUserId: currentUserId)
        ]
        for (key, value) in unknown {
            json[key] = value
        }

        return json
    }
}
