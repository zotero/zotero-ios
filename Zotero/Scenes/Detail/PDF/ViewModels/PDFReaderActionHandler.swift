//
//  PDFReaderActionHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 03/02/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import PSPDFKit
import RealmSwift
import RxSwift

extension DrawingPoint: SplittablePathPoint {
    var x: Double {
        return location.x
    }

    var y: Double {
        return location.y
    }
}

protocol AnnotationBoundingBoxConverter: AnyObject {
    func convertToDb(rect: CGRect, page: PageIndex) -> CGRect?
    func convertFromDb(rect: CGRect, page: PageIndex) -> CGRect?
    func convertToDb(point: CGPoint, page: PageIndex) -> CGPoint?
    func convertFromDb(point: CGPoint, page: PageIndex) -> CGPoint?
    func sortIndexMinY(rect: CGRect, page: PageIndex) -> CGFloat?
    func textOffset(rect: CGRect, page: PageIndex) -> Int?
}

final class PDFReaderActionHandler: ViewModelActionHandler, BackgroundDbProcessingActionHandler {
    typealias Action = PDFReaderAction
    typealias State = PDFReaderState

    struct PdfAnnotationChanges: OptionSet {
        typealias RawValue = UInt8

        let rawValue: UInt8

        static let color = PdfAnnotationChanges(rawValue: 1 << 0)
        static let boundingBox = PdfAnnotationChanges(rawValue: 1 << 1)
        static let rects = PdfAnnotationChanges(rawValue: 1 << 2)
        static let lineWidth = PdfAnnotationChanges(rawValue: 1 << 3)
        static let paths = PdfAnnotationChanges(rawValue: 1 << 4)
        static let contents = PdfAnnotationChanges(rawValue: 1 << 5)
        static let rotation = PdfAnnotationChanges(rawValue: 1 << 6)
        static let fontSize = PdfAnnotationChanges(rawValue: 1 << 7)

        static func stringValues(from changes: PdfAnnotationChanges) -> [String] {
            var rawChanges: [String] = []
            if changes.contains(.color) {
                rawChanges.append(contentsOf: ["color", "alpha"])
            }
            if changes.contains(.rects) {
                rawChanges.append("rects")
            }
            if changes.contains(.boundingBox) {
                rawChanges.append("boundingBox")
            }
            if changes.contains(.lineWidth) {
                rawChanges.append("lineWidth")
            }
            if changes.contains(.paths) {
                rawChanges.append(contentsOf: ["lines", "lineArray"])
            }
            if changes.contains(.contents) {
                rawChanges.append("contents")
            }
            if changes.contains(.rotation) {
                rawChanges.append("rotation")
            }
            if changes.contains(.fontSize) {
                rawChanges.append("fontSize")
            }
            return rawChanges
        }
    }

    unowned let dbStorage: DbStorage
    unowned let annotationPreviewController: AnnotationPreviewController
    unowned let pdfThumbnailController: PDFThumbnailController
    private unowned let htmlAttributedStringConverter: HtmlAttributedStringConverter
    private unowned let schemaController: SchemaController
    private unowned let fileStorage: FileStorage
    private unowned let idleTimerController: IdleTimerController
    private unowned let dateParser: DateParser
    private unowned let lastReadWatcher: LastReadWatcher
    let backgroundQueue: DispatchQueue
    private let disposeBag: DisposeBag

    private var pdfDisposeBag: DisposeBag
    private var pageDebounceDisposeBag: DisposeBag?
    private var freeTextAnnotationRotationDebounceDisposeBagByKey: [String: DisposeBag]
    private var debouncedFreeTextAnnotationAndChangesByKey: [String: ([String], PSPDFKit.FreeTextAnnotation)]
    weak var delegate: PDFReaderContainerDelegate?
    private(set) var annotationProvider: PDFReaderAnnotationProvider?
    /// `true` while reading mode is presented over this reader.
    private var isReadingModePresented = false
    /// Number of document changes per annotation key which were not written to the database yet. While an annotation has pending writes, the document
    /// is ahead of the database, so database changes of that annotation are not applied to the document.
    private var pendingDocumentWriteCountByKey: [String: Int] = [:]
    /// Tags of annotations removed by a merge, which are set again when undo adds them back to the document.
    private var tagsToRestoreByKey: [String: [Tag]] = [:]

    init(
        dbStorage: DbStorage,
        annotationPreviewController: AnnotationPreviewController,
        pdfThumbnailController: PDFThumbnailController,
        htmlAttributedStringConverter: HtmlAttributedStringConverter,
        schemaController: SchemaController,
        fileStorage: FileStorage,
        idleTimerController: IdleTimerController,
        dateParser: DateParser,
        lastReadWatcher: LastReadWatcher
    ) {
        self.dbStorage = dbStorage
        self.annotationPreviewController = annotationPreviewController
        self.pdfThumbnailController = pdfThumbnailController
        self.htmlAttributedStringConverter = htmlAttributedStringConverter
        self.schemaController = schemaController
        self.fileStorage = fileStorage
        self.idleTimerController = idleTimerController
        self.dateParser = dateParser
        self.lastReadWatcher = lastReadWatcher
        backgroundQueue = DispatchQueue(label: "org.zotero.Zotero.PDFReaderActionHandler.queue", qos: .userInteractive)
        pdfDisposeBag = DisposeBag()
        freeTextAnnotationRotationDebounceDisposeBagByKey = [:]
        debouncedFreeTextAnnotationAndChangesByKey = [:]
        disposeBag = DisposeBag()
    }

    deinit {
        DDLogInfo("PDFReaderActionHandler deinitialized")
    }

    func process(action: PDFReaderAction, in viewModel: ViewModel<PDFReaderActionHandler>) {
        switch action {
        case .prepareDocumentProvider:
            prepareDocumentProvider(in: viewModel)

        case .loadDocumentData:
            loadDocumentData(in: viewModel)

        case .selectAnnotation(let key):
            guard !viewModel.state.sidebarEditingEnabled && key != viewModel.state.selectedAnnotationKey else { return }
            select(key: key, didSelectInDocument: false, in: viewModel)

        case .selectAnnotationFromDocument(let key):
            guard !viewModel.state.sidebarEditingEnabled && key != viewModel.state.selectedAnnotationKey else { return }
            select(key: key, didSelectInDocument: true, in: viewModel)

        case .deselectSelectedAnnotation:
            select(key: nil, didSelectInDocument: false, in: viewModel)

        case .deselectSelectedAnnotationFromDocument:
            select(key: nil, didSelectInDocument: true, in: viewModel)

        case .removeAnnotation(let key):
            removeAnnotations([key], in: viewModel)

        case .removeAnnotations(let keys):
            removeAnnotations(keys, in: viewModel)

        case .mergeAnnotations(let annotations):
            mergeAnnotations(annotations, in: viewModel)

        case .parseAndCacheText(let key, let text, let font):
            updateTextCache(key: key, text: text, font: font, viewModel: viewModel, notifyListeners: false)

        case .parseAndCacheComment(let key, let comment):
            update(viewModel: viewModel, notifyListeners: false) { state in
                state.comments[key] = htmlAttributedStringConverter.convert(text: comment, baseAttributes: [.font: state.commentFont])
            }

        case .setComment(let key, let comment):
            set(comment: comment, key: key, viewModel: viewModel)

        case .setColor(let key, let color):
            set(color: color, key: key, viewModel: viewModel)

        case .setLineWidth(let key, let width):
            set(lineWidth: width, key: key, viewModel: viewModel)

        case .setFontSize(let key, let size):
            set(fontSize: size, key: key, viewModel: viewModel)

        case .setCommentActive(let isActive):
            guard viewModel.state.selectedAnnotationKey != nil,
                  viewModel.state.selectedAnnotationCommentActive != isActive
            else { return }
            update(viewModel: viewModel, notifyListeners: false) { state in
                state.selectedAnnotationCommentActive = isActive
            }

        case .setTags(let key, let tags):
            set(tags: tags, key: key, viewModel: viewModel)

        case .updateAnnotationProperties(let key, let type, let color, let lineWidth, let fontSize, let pageLabel, let highlightText, let highlightFont):
            set(
                type: type,
                color: color,
                lineWidth: lineWidth,
                fontSize: fontSize,
                pageLabel: pageLabel,
                highlightText: highlightText,
                highlightFont: highlightFont,
                key: key,
                viewModel: viewModel
            )

        case .userInterfaceStyleChanged(let interfaceStyle):
            userInterfaceChanged(interfaceStyle: interfaceStyle, in: viewModel)

        case .setToolOptions(let hex, let size, let tool):
            setToolOptions(hex: hex, size: size, tool: tool, in: viewModel)

        case .createImage(let pageIndex, let origin):
            addImage(onPage: pageIndex, origin: origin, in: viewModel)

        case .createNote(let pageIndex, let origin):
            addNote(onPage: pageIndex, origin: origin, in: viewModel)

        case .createHighlight(let pageIndex, let rects, let color):
            addHighlightOrUnderline(isHighlight: true, onPage: pageIndex, rects: rects, explicitColor: color, in: viewModel)

        case .createUnderline(let pageIndex, let rects, let color):
            addHighlightOrUnderline(isHighlight: false, onPage: pageIndex, rects: rects, explicitColor: color, in: viewModel)

        case .setVisiblePage(let page, let userActionFromDocument, let fromThumbnailList):
            set(page: page, userActionFromDocument: userActionFromDocument, fromThumbnailList: fromThumbnailList, in: viewModel)

        case .submitPendingPage(let page):
            guard pageDebounceDisposeBag != nil else { return }
            pageDebounceDisposeBag = nil
            store(page: page, in: viewModel)

        case .export(let includeAnnotations):
            export(includeAnnotations: includeAnnotations, viewModel: viewModel)

        case .setSettings(let settings):
            update(settings: settings, in: viewModel)

        case .changeIdleTimerDisabled(let disabled):
            changeIdleTimer(disabled: disabled)

        case .setSidebarEditingEnabled(let enabled):
            setSidebar(editing: enabled, in: viewModel)

        case .filterAnnotations(let searchTerm, let filter):
            filterAnnotations(with: searchTerm, filter: filter, in: viewModel)

        case .deinitialiseReader:
            pdfThumbnailController.stop(forKey: viewModel.state.key, libraryId: viewModel.state.library.identifier)
            lastReadWatcher.submit(key: viewModel.state.key, libraryId: viewModel.state.library.identifier, date: Date())

        case .setReadingModePresented(let isPresented):
            let wasPresented = isReadingModePresented
            isReadingModePresented = isPresented
            if wasPresented && !isPresented {
                // Reading position could change in reading mode, move the document to it.
                update(viewModel: viewModel) { state in
                    state.changes = .visiblePageFromReadingMode
                }
            }

        case .unlock(let password):
            let result = viewModel.state.document.unlock(withPassword: password)
            update(viewModel: viewModel) { state in
                state.unlockSuccessful = result
                state.unlockPassword = result ? password : nil
            }
        }
    }

    // MARK: - Appearance changes

    private func userInterfaceChanged(interfaceStyle: UIUserInterfaceStyle, in viewModel: ViewModel<PDFReaderActionHandler>) {
        guard viewModel.state.interfaceStyle != interfaceStyle else { return }
        // Always update interface style so that we have current value when `automatic` is selected
        let appearanceDidChange = viewModel.state.settings.appearance == .automatic
        if appearanceDidChange {
            updateAnnotations(to: .from(appearanceMode: .automatic, interfaceStyle: interfaceStyle), in: viewModel)
        }
        update(viewModel: viewModel) { state in
            state.interfaceStyle = interfaceStyle
            if appearanceDidChange {
                state.changes = .appearance
            }
        }
    }

    private func updateAnnotations(to appearance: Appearance, in viewModel: ViewModel<PDFReaderActionHandler>) {
        annotationProvider?.update(appearance: appearance)
    }

    // MARK: - Reader actions

    private func setSidebar(editing enabled: Bool, in viewModel: ViewModel<PDFReaderActionHandler>) {
        guard viewModel.state.sidebarEditingEnabled != enabled else { return }
        update(viewModel: viewModel) { state in
            state.sidebarEditingEnabled = enabled
            if enabled {
                // Deselect selected annotation before editing
                _select(key: nil, didSelectInDocument: false, state: &state)
            }
        }
    }

    private func changeIdleTimer(disabled: Bool) {
        if disabled {
            idleTimerController.startCustomIdleTimer()
        } else {
            idleTimerController.stopCustomIdleTimer()
        }
    }

    private func update(settings: PDFSettings, in viewModel: ViewModel<PDFReaderActionHandler>) {
        let appearanceDidChange = settings.appearance != viewModel.state.settings.appearance
        if appearanceDidChange {
            updateAnnotations(to: .from(appearanceMode: settings.appearance, interfaceStyle: viewModel.state.interfaceStyle), in: viewModel)
        }
        // Update local state
        update(viewModel: viewModel) { state in
            state.settings = settings
            state.changes = .settings
            if appearanceDidChange {
                state.changes.insert(.appearance)
            }
        }
        // Store new settings to defaults
        Defaults.shared.pdfSettings = settings
    }

    private func set(page: Int, userActionFromDocument: Bool, fromThumbnailList: Bool, in viewModel: ViewModel<PDFReaderActionHandler>) {
        let pageCount = viewModel.state.document.pageCount
        guard page >= 0, page < pageCount else {
            // PSPDFKit may set Int.max as the page when zooming on a one page document.
            DDLogWarn("PDFReaderActionHandler: ignored setting page: \(page) because it is out of bounds \(0)..<\(pageCount)")
            return
        }
        guard viewModel.state.visiblePage != page else { return }
        annotationProvider?.setVisiblePage(PageIndex(page))

        update(viewModel: viewModel) { state in
            state.visiblePage = page
            state.changes = .visiblePage
            if userActionFromDocument {
                state.changes.insert(.visiblePageFromDocument)
            }
            if fromThumbnailList {
                state.changes.insert(.visiblePageFromThumbnailList)
            }
        }

        lastReadWatcher.submitAfterDelay(key: viewModel.state.key, libraryId: viewModel.state.library.identifier, date: Date())

        let disposeBag = DisposeBag()
        pageDebounceDisposeBag = disposeBag

        Single<Int>.timer(.seconds(3), scheduler: MainScheduler.instance)
                   .subscribe(onSuccess: { [weak self, weak viewModel] _ in
                       guard let self, let viewModel else { return }
                       store(page: page, in: viewModel)
                       pageDebounceDisposeBag = nil
                   })
                   .disposed(by: disposeBag)
    }

    private func store(page: Int, in viewModel: ViewModel<PDFReaderActionHandler>) {
        let request = StorePageForItemDbRequest(key: viewModel.state.key, libraryId: viewModel.state.library.identifier, page: "\(page)")
        perform(request: request) { error in
            guard let error else { return }
            // TODO: - handle error
            DDLogError("PDFReaderActionHandler: can't store page - \(error)")
        }
    }

    private func export(includeAnnotations: Bool, viewModel: ViewModel<PDFReaderActionHandler>) {
        guard let url = viewModel.state.document.fileURL else { return }
        let boundingBoxConverter = viewModel.state.document

        update(viewModel: viewModel) { state in
            state.exportState = .preparing
            state.changes.insert(.export)
        }

        let annotations: [PSPDFKit.Annotation]

        if !includeAnnotations {
            annotations = []
        } else {
            annotations = AnnotationConverter.annotations(
                from: viewModel.state.databaseAnnotations,
                type: .export,
                appearance: .light,
                currentUserId: viewModel.state.userId,
                library: viewModel.state.library,
                displayName: viewModel.state.displayName,
                username: viewModel.state.username,
                documentPageCount: viewModel.state.document.pageCount,
                boundingBoxConverter: boundingBoxConverter
            )
        }

        PDFDocumentExporter.export(
            annotations: annotations,
            key: viewModel.state.key,
            libraryId: viewModel.state.library.identifier,
            url: url,
            fileStorage: fileStorage,
            dbStorage: dbStorage,
            completed: { [weak self, weak viewModel] result in
                guard let self, let viewModel else { return }
                finishExport(result: result, viewModel: viewModel)
            }
        )
    }

    private func finishExport(result: Result<File, PDFDocumentExporter.Error>, viewModel: ViewModel<PDFReaderActionHandler>) {
        update(viewModel: viewModel) { state in
            switch result {
            case .success(let file):
                state.exportState = .exported(file)
                state.changes.insert(.export)

            case .failure(let error):
                state.exportState = .failed(error)
                state.changes.insert(.export)
            }
        }
    }

    private func setToolOptions(hex: String?, size: CGFloat?, tool: PSPDFKit.Annotation.Tool, in viewModel: ViewModel<PDFReaderActionHandler>) {
        if let hex = hex {
            switch tool {
            case .highlight:
                Defaults.shared.highlightColorHex = hex

            case .note:
                Defaults.shared.noteColorHex = hex

            case .square:
                Defaults.shared.squareColorHex = hex

            case .ink:
                Defaults.shared.inkColorHex = hex

            case .underline:
                Defaults.shared.underlineColorHex = hex

            case .freeText:
                Defaults.shared.textColorHex = hex

            default: return
            }
        }

        if let size = size {
            switch tool {
            case .eraser:
                Defaults.shared.activeEraserSize = Float(size)

            case .ink:
                Defaults.shared.activeLineWidth = Float(size)

            case .freeText:
                Defaults.shared.activeFontSize = Float(size)

            default: break
            }
        }

        update(viewModel: viewModel) { state in
            if let hex = hex {
                state.toolColors[tool] = UIColor(hex: hex)
                state.changedColorForTool = tool
            }

            if let size = size {
                switch tool {
                case .ink:
                    state.activeLineWidth = size
                    state.changes = .activeLineWidth

                case .eraser:
                    state.activeEraserSize = size
                    state.changes = .activeEraserSize

                case .freeText:
                    state.activeFontSize = size
                    state.changes = .activeFontSize
                    
                default: break
                }
            }
        }
    }

    private func mergeAnnotations(_ annotations: Set<PDFReaderAnnotationKey>, in viewModel: ViewModel<PDFReaderActionHandler>) {
        let toMerge = sortedSyncableAnnotationsAndDocumentAnnotations(from: annotations, state: viewModel.state)

        guard toMerge.count > 1, let oldest = toMerge.first else { return }

        do {
            switch oldest.0.type {
            case .ink:
                try merge(inkAnnotations: toMerge, in: viewModel)

            case .highlight:
                break
//                merge(highlightAnnotations: toMerge, in: viewModel)

            default:
                break
            }
        } catch let error {
            update(viewModel: viewModel) { state in
                state.error = (error as? PDFReaderState.Error) ?? .unknown
            }
        }

        func sortedSyncableAnnotationsAndDocumentAnnotations(from selected: Set<PDFReaderAnnotationKey>, state: PDFReaderState) -> [(PDFAnnotation, PSPDFKit.Annotation)] {
            var tuples: [(PDFAnnotation, PSPDFKit.Annotation)] = []

            for (page, annotations) in groupedAnnotationsByPage(from: selected, state: state) {
                for annotation in annotations {
                    guard let documentAnnotation = annotationProvider?.annotation(at: PageIndex(page), with: annotation.key) else { continue }
                    tuples.append((annotation, documentAnnotation))
                }
            }

            return tuples.sorted(by: { lTuple, rTuple in
                if lTuple.0.dateAdded != rTuple.0.dateAdded {
                    return lTuple.0.dateAdded < rTuple.0.dateAdded
                }
                return lTuple.0.key < rTuple.0.key
            })

            func groupedAnnotationsByPage(from keys: Set<PDFReaderAnnotationKey>, state: PDFReaderState) -> [Int: [PDFAnnotation]] {
                var groupedAnnotations: [Int: [PDFAnnotation]] = [:]
                for key in keys {
                    guard let annotation = state.annotation(for: key) else { continue }
                    groupedAnnotations[annotation.page, default: []].append(annotation)
                }
                return groupedAnnotations
            }
        }

        func merge(inkAnnotations annotations: [(PDFAnnotation, PSPDFKit.Annotation)], in viewModel: ViewModel<PDFReaderActionHandler>) throws {
            guard let (oldestAnnotation, oldestInkAnnotation, lines, lineWidth, tags) = collectInkAnnotationData(from: annotations, in: viewModel) else { return }

            if AnnotationSplitter.splitPathsIfNeeded(paths: lines) != nil {
                throw PDFReaderState.Error.mergeTooBig
            }

            let toDeleteDocumentAnnotations = annotations.dropFirst().map({ $0.1 })

            let undoManager = viewModel.state.document.undoController.undoManager
            undoManager.beginUndoGrouping()

            // Update PDF document with merged annotations
            viewModel.state.document.undoController.recordCommand(named: nil, in: { recorder in
                recorder.record(changing: [oldestInkAnnotation]) {
                    let changes: PdfAnnotationChanges
                    oldestInkAnnotation.lines = lines
                    if oldestInkAnnotation.lineWidth != lineWidth {
                        changes = [.lineWidth, .paths]
                        oldestInkAnnotation.lineWidth = lineWidth
                    } else {
                        changes = [.paths]
                    }

                    NotificationCenter.default.post(
                        name: NSNotification.Name.PSPDFAnnotationChanged,
                        object: oldestInkAnnotation,
                        userInfo: [PSPDFAnnotationChangedNotificationKeyPathKey: PdfAnnotationChanges.stringValues(from: changes)]
                    )
                }

                recorder.record(removing: toDeleteDocumentAnnotations) {
                    viewModel.state.document.remove(annotations: toDeleteDocumentAnnotations)
                }
            })

            var removedTagsByKey: [String: [Tag]] = [:]
            for (annotation, _) in annotations.dropFirst() where !annotation.tags.isEmpty {
                removedTagsByKey[annotation.key] = annotation.tags
            }
            registerMergeTagsUndo(
                key: oldestAnnotation.key,
                tags: oldestAnnotation.tags,
                redoTags: tags,
                removedTagsByKey: removedTagsByKey,
                restoresRemovedAnnotations: true,
                viewModel: viewModel
            )

            undoManager.endUndoGrouping()

            // Update tags in merged annotation
            set(tags: tags, key: oldestAnnotation.key, viewModel: viewModel)

            typealias InkAnnotatationsData = (oldestAnnotation: PDFAnnotation, oldestDocumentAnnotation: PSPDFKit.InkAnnotation, lines: [[DrawingPoint]], lineWidth: CGFloat, tags: [Tag])

            func collectInkAnnotationData(from annotations: [(PDFAnnotation, PSPDFKit.Annotation)], in viewModel: ViewModel<PDFReaderActionHandler>) -> InkAnnotatationsData? {
                guard let (oldestAnnotation, oldestDocumentAnnotation) = annotations.first, let oldestInkAnnotation = oldestDocumentAnnotation as? PSPDFKit.InkAnnotation else { return nil }

                var lines: [[DrawingPoint]] = oldestInkAnnotation.lines ?? []
                var lineWidthData: [CGFloat: (Int, Date)] = [oldestInkAnnotation.lineWidth: (1, oldestAnnotation.dateAdded)]
                // TODO: - enable comment merging when ink annotations support commenting
//                var comment = oldestAnnotation.comment
                var tags: [Tag] = oldestAnnotation.tags

                for (annotation, documentAnnotation) in annotations.dropFirst() {
                    guard let inkAnnotation = documentAnnotation as? PSPDFKit.InkAnnotation else { continue }

                    lines += inkAnnotation.lines ?? []

                    if let (count, date) = lineWidthData[documentAnnotation.lineWidth] {
                        lineWidthData[documentAnnotation.lineWidth] = ((count + 1), min(date, annotation.dateAdded))
                    } else {
                        lineWidthData[documentAnnotation.lineWidth] = (1, annotation.dateAdded)
                    }

//                    comment += "\n\n" + annotation.comment

                    for tag in annotation.tags {
                        if !tags.contains(tag) {
                            tags.append(tag)
                        }
                    }
                }

                return (oldestAnnotation, oldestInkAnnotation, lines, chooseMergedLineWidth(from: lineWidthData), tags)

                /// Choose line width based on 2 properties. First choose line width which was used the most times.
                /// If multiple line widths were used the same amount of time, pick line width with oldest annotation.
                /// - parameter lineWidthData: Line widths data collected from annotations. It contains count of usage and date of oldest annotation grouped by lineWidth.
                /// - returns: Best line width based on above properties.
                func chooseMergedLineWidth(from lineWidthData: [CGFloat: (Int, Date)]) -> CGFloat {
                    if lineWidthData.isEmpty {
                        // Should never happen
                        return 1
                    }
                    if lineWidthData.keys.count == 1, let width = lineWidthData.keys.first {
                        return width
                    }

                    var data: [(lineWidth: CGFloat, count: Int, oldestCreationDate: Date)] = []
                    for (key, value) in lineWidthData {
                        data.append((key, value.0, value.1))
                    }

                    data.sort { lData, rData in
                        if lData.count != rData.count {
                            // If counts differ, sort in descending order.
                            return lData.count > rData.count
                        }

                        // Otherwise sort by date in ascending order.

                        if lData.oldestCreationDate == rData.oldestCreationDate {
                            // If dates are the same, just pick one
                            return true
                        }

                        return lData.oldestCreationDate < rData.oldestCreationDate
                    }

                    return data[0].lineWidth
                }
            }
        }
    }

//    private func merge(highlightAnnotations annotations: [(Annotation, PSPDFKit.Annotation)], in viewModel: ViewModel<PDFReaderActionHandler>) {
//        guard let (oldestAnnotation, oldestDocumentAnnotation) = annotations.first, let oldestHighlightAnnotation = oldestDocumentAnnotation as? PSPDFKit.HighlightAnnotation,
//              let indexPath = indexPath(for: oldestAnnotation.key, in: viewModel.state.annotations) else { return }
//
//        var rects: [CGRect] = oldestHighlightAnnotation.rects ?? []
//        var comment = oldestAnnotation.comment
//        var tags: [Tag] = oldestAnnotation.tags
//
//        for (annotation, documentAnnotation) in annotations.dropFirst() {
//            guard let highlightAnnotation = documentAnnotation as? PSPDFKit.HighlightAnnotation else { continue }
//            if let _rects = highlightAnnotation.rects {
//                merge(rects: &rects, with: _rects)
//            }
//            comment += "\n\n" + annotation.comment
//            for tag in annotation.tags {
//                if !tags.contains(tag) {
//                    tags.append(tag)
//                }
//            }
//        }
//
//        let toDeleteDocumentAnnotations = annotations.dropFirst().map({ $0.1 })
//        let toDeleteKeys = toDeleteDocumentAnnotations.compactMap({ $0.key })
//
//        update(viewModel: viewModel) { state in
//            state.ignoreNotifications[.PSPDFAnnotationsRemoved] = Set(toDeleteKeys)
//            state.ignoreNotifications[.PSPDFAnnotationChanged] = [oldestAnnotation.key]
//        }
//
//        viewModel.state.document.undoController.recordCommand(named: nil, in: { recorder in
//            recorder.record(changing: [oldestHighlightAnnotation]) {
//                oldestHighlightAnnotation.rects = rects
//                NotificationCenter.default.post(name: NSNotification.Name.PSPDFAnnotationChanged, object: oldestHighlightAnnotation,
//                                                userInfo: [PSPDFAnnotationChangedNotificationKeyPathKey: ["rects", "boundingBox"]])
//            }
//
//            recorder.record(removing: toDeleteDocumentAnnotations) {
//                viewModel.state.document.remove(annotations: toDeleteDocumentAnnotations)
//            }
//        })
//
//        let sortIndex = AnnotationConverter.sortIndex(from: oldestHighlightAnnotation, boundingBoxConverter: viewModel.state.document)
//        let updatedAnnotation = oldestAnnotation.copy(tags: tags).copy(comment: comment).copy(rects: rects, sortIndex: sortIndex)
//        let attributedComment = htmlAttributedStringConverter.convert(text: comment, baseAttributes: [.font: viewModel.state.commentFont])
//
//        update(viewModel: viewModel) { state in
//            update(state: &state, with: updatedAnnotation, from: oldestAnnotation, at: indexPath, shouldReload: true)
//            state.comments[updatedAnnotation.key] = attributedComment
//            remove(annotations: toDeleteDocumentAnnotations, from: &state)
//        }
//    }
//
//    private func merge(rects: inout [CGRect], with rects2: [CGRect]) {
//        for rect2 in rects2 {
//            var didMerge: Bool = false
//
//            for (idx, rect) in rects.enumerated() {
//                guard rect.intersects(rect2) else { continue }
//
//                let newRect = rect.union(rect2)
//                rects[idx] = newRect
//
//                didMerge = true
//                break
//            }
//
//            if !didMerge {
//                rects.append(rect2)
//            }
//        }
//    }

    private func filterAnnotations(with term: String?, filter: AnnotationsFilter?, in viewModel: ViewModel<PDFReaderActionHandler>) {
        guard term != viewModel.state.searchTerm || filter != viewModel.state.filter else { return }
        annotationProvider?.updateFilter(term: term, filter: filter)
        update(viewModel: viewModel) { state in
            state.searchTerm = term
            state.filter = filter
        }
    }

    /// Returns document annotations which represent given annotation. An annotation spanning a page break is represented by one document annotation on each page.
    /// - parameter annotation: Annotation to find.
    /// - parameter pageCount: Page count of document.
    /// - parameter loadingPages: `true` if annotations of pages which are not loaded yet should be loaded, `false` to find only loaded annotations.
    /// - returns: Document annotations, the first part first.
    private func pdfAnnotations(for annotation: PDFAnnotation, pageCount: PageCount, loadingPages: Bool = true) -> [PSPDFKit.Annotation] {
        return annotation.pages.compactMap({ page -> PSPDFKit.Annotation? in
            guard page >= 0, page < Int(pageCount) else { return nil }
            let pdfAnnotation = loadingPages ? annotationProvider?.annotation(at: PageIndex(page), with: annotation.key) : annotationProvider?.annotationIfLoaded(at: PageIndex(page), with: annotation.key)
            guard let pdfAnnotation else { return nil }
            // A document annotation on the next page with the same key has to be the next page part.
            guard page == annotation.page || pdfAnnotation.crossPagePart == .next else { return nil }
            return pdfAnnotation
        })
    }

    // MARK: - Pending document writes

    /// Marks annotations changed in the document, whose changes will be written to the database.
    private func beginDocumentWrites(keys: [String]) {
        for key in keys {
            pendingDocumentWriteCountByKey[key, default: 0] += 1
        }
    }

    /// Marks database writes of document changes as done, once they were enqueued. Database requests are performed serially on `backgroundQueue`,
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

    /// Finds the other part of an annotation spanning a page break, either in given annotations, or in the document.
    /// - parameter annotation: Part of an annotation spanning a page break.
    /// - parameter annotations: Annotations which are searched first.
    /// - parameter pageCount: Page count of document.
    /// - returns: The other part, `nil` if `annotation` is not part of an annotation spanning a page break, or the other part can't be found.
    private func otherCrossPagePart(of annotation: PSPDFKit.Annotation, in annotations: [PSPDFKit.Annotation], pageCount: PageCount) -> PSPDFKit.Annotation? {
        guard let key = annotation.key, let part = annotation.crossPagePart else { return nil }
        let otherPart: PSPDFKit.Annotation.CrossPagePart = part == .first ? .next : .first
        if let found = annotations.first(where: { $0.key == key && $0.crossPagePart == otherPart }) {
            return found
        }
        let otherPageIndex: PageIndex
        switch otherPart {
        case .first:
            guard annotation.pageIndex > 0 else { return nil }
            otherPageIndex = annotation.pageIndex - 1

        case .next:
            guard annotation.pageIndex + 1 < pageCount else { return nil }
            otherPageIndex = annotation.pageIndex + 1
        }
        guard let documentAnnotation = annotationProvider?.annotation(at: otherPageIndex, with: key), documentAnnotation.crossPagePart == otherPart else { return nil }
        return documentAnnotation
    }

    /// Set selected annotation. Also sets `focusDocumentLocation` if needed.
    /// - parameter key: Annotation key to be selected. Deselects current annotation if `nil`.
    /// - parameter didSelectInDocument: `true` if annotation was selected in document, false if it was selected in sidebar.
    /// - parameter viewModel: ViewModel.
    private func select(key: PDFReaderAnnotationKey?, didSelectInDocument: Bool, in viewModel: ViewModel<PDFReaderActionHandler>) {
        update(viewModel: viewModel) { state in
            _select(key: key, didSelectInDocument: didSelectInDocument, state: &state)
        }
    }

    private func _select(key: PDFReaderAnnotationKey?, didSelectInDocument: Bool, state: inout PDFReaderState) {
        guard key != state.selectedAnnotationKey else { return }

        if (state.selectedAnnotationKey != nil) && state.selectedAnnotationCommentActive {
            state.selectedAnnotationCommentActive = false
        }

        state.selectedAnnotationKey = key
        state.selectionFromDocument = didSelectInDocument
        state.changes.insert(.selection)

        guard let key else { return }
        if !didSelectInDocument, let annotation = state.annotation(for: key) {
            state.focusDocumentLocation = (annotation.page, annotation.boundingBox(boundingBoxConverter: state.document))
        }
    }

    // MARK: - Annotation management

    private func tool(from annotationType: AnnotationType) -> PSPDFKit.Annotation.Tool {
        switch annotationType {
        case .note:
            return .note

        case .highlight:
            return .highlight

        case .image:
            return .square

        case .ink:
            return .ink

        case .underline:
            return .underline

        case .freeText:
            return .freeText
        }
    }

    private func addImage(onPage pageIndex: PageIndex, origin: CGPoint, in viewModel: ViewModel<PDFReaderActionHandler>) {
        guard let activeColor = viewModel.state.toolColors[tool(from: .image)] else { return }
        let color = AnnotationColorGenerator.color(from: activeColor, type: .image, appearance: viewModel.state.appearance).color
        let rect = CGRect(origin: origin, size: CGSize(width: 100, height: 100))

        let square = SquareAnnotation()
        square.pageIndex = pageIndex
        square.boundingBox = rect
        square.borderColor = color
        square.lineWidth = AnnotationsConfig.imageAnnotationLineWidth

        viewModel.state.document.undoController.recordCommand(named: nil, adding: [square]) {
            viewModel.state.document.add(annotations: [square], options: nil)
        }
    }

    private func addNote(onPage pageIndex: PageIndex, origin: CGPoint, in viewModel: ViewModel<PDFReaderActionHandler>) {
        guard let activeColor = viewModel.state.toolColors[tool(from: .note)] else { return }
        let color = AnnotationColorGenerator.color(from: activeColor, type: .note, appearance: viewModel.state.appearance).color
        let rect = CGRect(origin: origin, size: AnnotationsConfig.noteAnnotationSize)

        let note = NoteAnnotation(contents: "")
        note.pageIndex = pageIndex
        note.boundingBox = rect
        note.borderStyle = .dashed
        note.color = color

        viewModel.state.document.undoController.recordCommand(named: nil, adding: [note]) {
            viewModel.state.document.add(annotations: [note], options: nil)
        }
    }

    private func addHighlightOrUnderline(isHighlight: Bool, onPage pageIndex: PageIndex, rects: [CGRect], explicitColor: String? = nil, in viewModel: ViewModel<PDFReaderActionHandler>) {
        guard let activeColor = explicitColor.flatMap({ UIColor(hex: $0) }) ?? viewModel.state.toolColors[tool(from: isHighlight ? .highlight : .underline)] else { return }
        let (color, alpha, blendMode) = AnnotationColorGenerator.color(from: activeColor, type: isHighlight ? .highlight : .underline, appearance: viewModel.state.appearance)

        let annotation = isHighlight ? HighlightAnnotation() : UnderlineAnnotation()
        annotation.rects = rects
        annotation.boundingBox = AnnotationBoundingBoxCalculator.boundingBox(from: rects)
        annotation.alpha = alpha
        annotation.color = color
        if let blendMode {
            annotation.blendMode = blendMode
        }
        annotation.pageIndex = pageIndex

        viewModel.state.document.undoController.recordCommand(named: nil, adding: [annotation]) {
            viewModel.state.document.add(annotations: [annotation], options: nil)
        }
    }

    private func removeAnnotations(_ annotationKeys: Set<PDFReaderAnnotationKey>, in viewModel: ViewModel<PDFReaderActionHandler>) {
        guard !annotationKeys.isEmpty else { return }
        let pageCount = viewModel.state.document.pageCount
        let documentAnnotations = annotationKeys.filter({ $0.type == .database }).flatMap({ key -> [PSPDFKit.Annotation] in
            guard let annotation = viewModel.state.annotation(for: key) else { return [] }
            return pdfAnnotations(for: annotation, pageCount: pageCount)
        })
        remove(annotations: documentAnnotations, in: viewModel.state.document)

        func remove(annotations: [PSPDFKit.Annotation], in document: PSPDFKit.Document) {
            document.undoController.recordCommand(named: nil, removing: annotations) {
                for annotation in annotations {
                    if annotation.flags.contains(.readOnly) {
                        annotation.flags.remove(.readOnly)
                    }
                }
                document.remove(annotations: annotations, options: nil)
            }
        }
    }

    private func set(lineWidth: CGFloat, key: String, viewModel: ViewModel<PDFReaderActionHandler>) {
        guard let annotation = viewModel.state.annotation(for: PDFReaderAnnotationKey(key: key, type: .database)) else { return }
        update(annotation: annotation, lineWidth: lineWidth, in: viewModel)
    }

    private func set(fontSize: CGFloat, key: String, viewModel: ViewModel<PDFReaderActionHandler>) {
        guard let annotation = viewModel.state.annotation(for: PDFReaderAnnotationKey(key: key, type: .database)) else { return }
        update(annotation: annotation, fontSize: fontSize, in: viewModel)
    }

    private func set(color: String, key: String, viewModel: ViewModel<PDFReaderActionHandler>) {
        guard let annotation = viewModel.state.annotation(for: PDFReaderAnnotationKey(key: key, type: .database)) else { return }
        update(annotation: annotation, color: (color, viewModel.state.appearance), in: viewModel)
    }

    private func set(comment: NSAttributedString, key: String, viewModel: ViewModel<PDFReaderActionHandler>) {
        guard let annotation = viewModel.state.annotation(for: PDFReaderAnnotationKey(key: key, type: .database)) else { return }

        let htmlComment = htmlAttributedStringConverter.convert(attributedString: comment)

        update(viewModel: viewModel) { state in
            state.comments[key] = comment
        }

        update(annotation: annotation, contents: htmlComment, in: viewModel)
    }

    /// Registers undo of tags changed by a merge, which alternates between undo and redo.
    /// - parameter restoresRemovedAnnotations: `true` if this undo adds the annotations removed by the merge back.
    private func registerMergeTagsUndo(
        key: String,
        tags: [Tag],
        redoTags: [Tag],
        removedTagsByKey: [String: [Tag]],
        restoresRemovedAnnotations: Bool,
        viewModel: ViewModel<PDFReaderActionHandler>
    ) {
        viewModel.state.document.undoController.undoManager.registerUndo(withTarget: self) { [weak viewModel] handler in
            guard let viewModel else { return }
            handler.set(tags: tags, key: key, viewModel: viewModel)
            for (removedKey, removedTags) in removedTagsByKey {
                handler.tagsToRestoreByKey[removedKey] = restoresRemovedAnnotations ? removedTags : nil
            }
            handler.registerMergeTagsUndo(
                key: key,
                tags: redoTags,
                redoTags: tags,
                removedTagsByKey: removedTagsByKey,
                restoresRemovedAnnotations: !restoresRemovedAnnotations,
                viewModel: viewModel
            )
        }
    }

    private func set(tags: [Tag], key: String, viewModel: ViewModel<PDFReaderActionHandler>) {
        let request = EditTagsForItemDbRequest(key: key, libraryId: viewModel.state.library.identifier, tags: tags)
        perform(request: request) { [weak self, weak viewModel] error in
            guard let error, let self, let viewModel else { return }

            DDLogError("PDFReaderActionHandler: can't set tags \(key) - \(error)")

            update(viewModel: viewModel) { state in
                state.error = .cantUpdateAnnotation
            }
        }
    }

    private func set(
        type: AnnotationType,
        color: String,
        lineWidth: CGFloat,
        fontSize: CGFloat,
        pageLabel: String,
        highlightText: NSAttributedString,
        highlightFont: UIFont,
        key: String,
        viewModel: ViewModel<PDFReaderActionHandler>
    ) {
        // `type`, `lineWidth`, `fontSize` and `color` is stored in `Document`, update document, which will trigger a notification wich will update the DB
        guard let annotation = viewModel.state.annotation(for: PDFReaderAnnotationKey(key: key, type: .database)) else { return }
        update(annotation: annotation, type: type, color: (color, viewModel.state.appearance), lineWidth: lineWidth, fontSize: fontSize, in: viewModel)

        // Update remaining values directly
        let text = htmlAttributedStringConverter.convert(attributedString: highlightText)
        let values = [
            KeyBaseKeyPair(key: FieldKeys.Item.Annotation.pageLabel, baseKey: nil): pageLabel,
            KeyBaseKeyPair(key: FieldKeys.Item.Annotation.text, baseKey: nil): text
        ]
        let request = EditItemFieldsDbRequest(key: key, libraryId: viewModel.state.library.identifier, fieldValues: values, dateParser: dateParser)
        perform(request: request) { [weak self, weak viewModel] error in
            guard let self, let viewModel else { return }
            if let error {
                DDLogError("PDFReaderActionHandler: can't update annotation \(key) - \(error)")

                update(viewModel: viewModel) { state in
                    state.error = .cantUpdateAnnotation
                }
                return
            }
            updateTextCache(key: key, text: text, font: highlightFont, viewModel: viewModel, notifyListeners: true)
        }
    }

    private func update(
        annotation: PDFAnnotation,
        type: AnnotationType? = nil,
        color: (String, Appearance)? = nil,
        lineWidth: CGFloat? = nil,
        fontSize: CGFloat? = nil,
        contents: String? = nil,
        in viewModel: ViewModel<PDFReaderActionHandler>
    ) {
        let document = viewModel.state.document
        // An annotation spanning a page break is represented by a document annotation on each page, all of them need to be updated.
        let documentAnnotations = pdfAnnotations(for: annotation, pageCount: document.pageCount)
        guard !documentAnnotations.isEmpty else { return }
        // If type changed, we need to remove the old annotation and insert a new one with proper types.
        if let type, annotation.type != type {
            changeType(to: type)
        } else {
            // Otherwise just update existing annotation
            updateProperties()
        }

        func changeType(to type: AnnotationType) {
            // Parts of an annotation spanning a page break need to share a key, so that they are stored as one annotation. Otherwise the key is assigned when the annotation is added.
            let sharedKey: String? = documentAnnotations.count > 1 ? KeyGenerator.newKey : nil
            var newAnnotations: [PSPDFKit.Annotation] = []

            for pdfAnnotation in documentAnnotations {
                let newAnnotation: PSPDFKit.Annotation
                switch (type, annotation.type) {
                case (.highlight, .underline):
                    newAnnotation = HighlightAnnotation()

                case (.underline, .highlight):
                    newAnnotation = UnderlineAnnotation()

                default:
                    return
                }

                if let (color, appearance) = color, color != annotation.color {
                    let (_color, alpha, blendMode) = AnnotationColorGenerator.color(from: UIColor(hex: color), type: type, appearance: appearance)
                    newAnnotation.color = _color
                    newAnnotation.alpha = alpha
                    if let blendMode {
                        newAnnotation.blendMode = blendMode
                    }
                    newAnnotation.baseColor = color
                } else {
                    newAnnotation.color = pdfAnnotation.color
                    newAnnotation.alpha = pdfAnnotation.alpha
                    newAnnotation.blendMode = pdfAnnotation.blendMode
                    newAnnotation.baseColor = annotation.color
                }

                newAnnotation.rects = pdfAnnotation.rects
                newAnnotation.boundingBox = pdfAnnotation.boundingBox
                newAnnotation.pageIndex = pdfAnnotation.pageIndex
                newAnnotation.contents = contents ?? pdfAnnotation.contents
                newAnnotation.user = pdfAnnotation.user
                newAnnotation.name = pdfAnnotation.name
                if let sharedKey {
                    newAnnotation.key = sharedKey
                    newAnnotation.crossPagePart = pdfAnnotation.crossPagePart
                }
                newAnnotations.append(newAnnotation)
            }

            document.undoController.recordCommand(named: nil, in: { recorder in
                recorder.record(removing: documentAnnotations) {
                    document.remove(annotations: documentAnnotations)
                }
                recorder.record(adding: newAnnotations) {
                    document.add(annotations: newAnnotations)
                }
            })
        }

        func updateProperties() {
            // Requested values are compared with the document annotation, the database annotation in state may lag behind the document.
            // All parts of an annotation spanning a page break share these properties, so the first part is compared.
            let pdfAnnotation = documentAnnotations[0]
            var changes: PdfAnnotationChanges = []
            if let lineWidth, let inkAnnotation = pdfAnnotation as? PSPDFKit.InkAnnotation, lineWidth.rounded(to: 3) != inkAnnotation.lineWidth.rounded(to: 3) {
                changes.insert(.lineWidth)
            }
            if let fontSize, let textAnnotation = pdfAnnotation as? PSPDFKit.FreeTextAnnotation, fontSize.rounded(to: 3) != textAnnotation.fontSize.rounded(to: 3) {
                changes.insert(.fontSize)
            }
            if let (color, _) = color, color != pdfAnnotation.baseColor {
                changes.insert(.color)
            }
            if let contents, contents != (pdfAnnotation.contents ?? "") {
                changes.insert(.contents)
            }

            guard !changes.isEmpty else { return }

            document.undoController.recordCommand(named: nil, changing: documentAnnotations) {
                for pdfAnnotation in documentAnnotations {
                    if changes.contains(.lineWidth), let inkAnnotation = pdfAnnotation as? PSPDFKit.InkAnnotation, let lineWidth {
                        inkAnnotation.lineWidth = lineWidth.rounded(to: 3)
                    }

                    if changes.contains(.color), let (color, appearance) = color {
                        let (_color, alpha, blendMode) = AnnotationColorGenerator.color(from: UIColor(hex: color), type: annotation.type, appearance: appearance)
                        pdfAnnotation.color = _color
                        pdfAnnotation.alpha = alpha
                        if let blendMode {
                            pdfAnnotation.blendMode = blendMode
                        }
                        pdfAnnotation.baseColor = color
                    }

                    if changes.contains(.contents), let contents {
                        pdfAnnotation.contents = contents
                    }

                    if changes.contains(.fontSize), let textAnnotation = pdfAnnotation as? PSPDFKit.FreeTextAnnotation, let fontSize {
                        textAnnotation.fontSize = CGFloat(fontSize)
                    }

                    NotificationCenter.default.post(
                        name: NSNotification.Name.PSPDFAnnotationChanged,
                        object: pdfAnnotation,
                        userInfo: [PSPDFAnnotationChangedNotificationKeyPathKey: PdfAnnotationChanges.stringValues(from: changes)]
                    )
                }
            }
        }
    }

    // MARK: - Store PDF notifications to DB

    /// Updates annotations based on insertions to PSPDFKit document.
    /// - parameter annotations: Annotations that were added to the document.
    /// - parameter viewModel: ViewModel.
    private func add(annotations: [PSPDFKit.Annotation], in viewModel: ViewModel<PDFReaderActionHandler>) {
        let boundingBoxConverter = viewModel.state.document

        DDLogInfo("PDFReaderActionHandler: annotations added - \(annotations.map({ "\(type(of: $0));key=\($0.key ?? "nil");" }))")

        let (keptAsIs, toRemove, toAdd) = transformIfNeeded(annotations: annotations, state: viewModel.state)
        for annotation in keptAsIs {
            guard addUserAndKeyIfNeeded(to: annotation, in: viewModel) else { continue }
            annotationProvider?.reindex(annotation: annotation, previousKey: annotation.uuid)
        }
        for annotation in toAdd {
            _ = addUserAndKeyIfNeeded(to: annotation, in: viewModel)
        }
        let finalAnnotations = keptAsIs + toAdd
        // Mark them like database annotations loaded by the provider, so that annotation filtering and metadata editability apply to them.
        // Local creations, transformations, type changes and undo/redo additions are not converted from the database.
        for annotation in finalAnnotations {
            annotation.source = .database
        }
        if !toRemove.isEmpty || !toAdd.isEmpty {
            let document = viewModel.state.document
            let undoController = document.undoController
            let undoManager = undoController.undoManager
            // Originally added annotations are transformed, so we remove them by performing last undo.
            // This also removes the undo command from the stack, allowing us to record the transformed addition.
            undoManager.disableUndoRegistration()
            if undoManager.canUndo {
                undoManager.undo()
            }
            undoManager.enableUndoRegistration()
            undoController.recordCommand(named: nil, adding: finalAnnotations) {
                // Remove may be superfluous, if those annotations are already removed by the undo.
                // Annotations are filtered, so only those that still need to are removed, to avoid an edge case where undocumented PSPDFKit expection
                // "The removed annotation does not belong to the current document" is thrown.
                let needRemove = toRemove.compactMap { annotationProvider?.annotation(at: $0.pageIndex, with: $0.key ?? $0.uuid) }
                if !needRemove.isEmpty {
                    document.remove(annotations: needRemove, options: [.suppressNotifications: true])
                }
                // Transformed annotations need to be added, before they are converted, otherwise their document property is nil.
                // Caution, if an annotation is added this way, with any empty string user, its user field will be converted to nil!
                document.add(annotations: finalAnnotations, options: [.suppressNotifications: true])
            }
        }

        guard !finalAnnotations.isEmpty else { return }
        let documentAnnotations: [PDFDocumentAnnotation] = finalAnnotations.compactMap { annotation in
            // Parts of an annotation spanning a page break are stored together as one annotation.
            let firstPart: PSPDFKit.Annotation
            let nextPagePart: PSPDFKit.Annotation?
            switch annotation.crossPagePart {
            case nil:
                firstPart = annotation
                nextPagePart = nil

            case .first:
                firstPart = annotation
                nextPagePart = otherCrossPagePart(of: annotation, in: finalAnnotations, pageCount: viewModel.state.document.pageCount)

            case .next:
                // Processed together with the first part, if it was added as well.
                guard !finalAnnotations.contains(where: { $0.crossPagePart == .first && $0.key == annotation.key }) else { return nil }
                guard let _firstPart = otherCrossPagePart(of: annotation, in: finalAnnotations, pageCount: viewModel.state.document.pageCount) else {
                    DDLogWarn("PDFReaderActionHandler: can't store next page part of \(annotation.key ?? "nil") without first part")
                    return nil
                }
                firstPart = _firstPart
                nextPagePart = annotation
            }

            let documentAnnotation = AnnotationConverter.annotation(
                from: firstPart,
                nextPagePart: nextPagePart,
                color: firstPart.baseColor,
                username: viewModel.state.username,
                displayName: viewModel.state.displayName,
                defaultPageLabel: viewModel.state.defaultAnnotationPageLabel,
                boundingBoxConverter: boundingBoxConverter
            )
            guard let documentAnnotation else { return nil }
            // Only create preview for annotations that will be added in the database.
            annotationPreviewController.store(
                for: firstPart,
                parentKey: viewModel.state.key,
                libraryId: viewModel.state.library.identifier,
                appearance: viewModel.state.appearance,
                notify: true,
                deletingOtherAppearances: false
            )
            return documentAnnotation
        }

        let request = CreateOrEditPDFAnnotationsDbRequest(
            attachmentKey: viewModel.state.key,
            libraryId: viewModel.state.library.identifier,
            annotations: documentAnnotations,
            userId: viewModel.state.userId,
            schemaController: schemaController,
            boundingBoxConverter: boundingBoxConverter
        )
        perform(request: request) { [weak self, weak viewModel] error in
            guard let error, let self, let viewModel else { return }

            DDLogError("PDFReaderActionHandler: can't add annotations - \(error)")

            update(viewModel: viewModel) { state in
                state.error = .cantAddAnnotations
            }
        }
        for annotation in documentAnnotations {
            guard let tags = tagsToRestoreByKey.removeValue(forKey: annotation.key) else { continue }
            set(tags: tags, key: annotation.key, viewModel: viewModel)
        }

        func transformIfNeeded(annotations: [PSPDFKit.Annotation], state: PDFReaderState) -> (keptAsIs: [PSPDFKit.Annotation], toRemove: [PSPDFKit.Annotation], toAdd: [PSPDFKit.Annotation]) {
            var keptAsIs: [PSPDFKit.Annotation] = []
            var toRemove: [PSPDFKit.Annotation] = []
            var toAdd: [PSPDFKit.Annotation] = []

            for annotation in annotations {
                guard let tool = tool(from: annotation), let activeColor = state.toolColors[tool] else { continue }
                // `AnnotationStateManager` doesn't apply the `blendMode` to created annotations, so it needs to be applied to newly created annotations here.
                let (_, _, blendMode) = AnnotationColorGenerator.color(from: activeColor, type: annotation.type.annotationType, appearance: viewModel.state.appearance)
                annotation.blendMode = blendMode ?? .normal

                // Either annotation is new (key not assigned) or the user used undo/redo and we check whether the annotation exists in DB.
                // Parts of an annotation spanning a page break are only added by undo/redo or a type change, they are never transformed.
                guard annotation.crossPagePart == nil && (annotation.key == nil || state.annotation(for: .init(key: annotation.key!, type: .database)) == nil) else {
                    keptAsIs.append(annotation)
                    continue
                }
                var workingAnnotation = annotation

                if let transformedAnnotation = transformHighlightOrUnderlineRectsIfNeeded(annotation: annotation) {
                    DDLogInfo("PDFReaderActionHandler: did transform highlight/underline annotation rects")
                    toRemove.append(annotation)
                    toAdd.append(transformedAnnotation)
                    workingAnnotation = transformedAnnotation
                }

                let splitAnnotations = splitIfNeeded(annotation: workingAnnotation)

                guard splitAnnotations.count > 1 else {
                    if workingAnnotation == annotation {
                        keptAsIs.append(annotation)
                    }
                    continue
                }
                DDLogInfo("PDFReaderActionHandler: did split annotations into \(splitAnnotations.count)")
                if workingAnnotation == annotation {
                    toRemove.append(annotation)
                } else {
                    toAdd.removeLast()
                }
                toAdd.append(contentsOf: splitAnnotations)
            }

            return (keptAsIs, toRemove, toAdd)

            // TODO: Remove if issues are fixed in PSPDFKit
            /// Transforms highlight/underline annotation if needed.
            /// (a) Merges rects that are in the same text line.
            /// (b) Trims different line rects that overlap. This is needed only for highlight annotations.
            ///     PSPDFKit 26.5.0 fixed the highlight annotation rendering so that overlapping rects don't blend,
            ///     but rects values are exactly the same as before, so we still need to transform them for our needs.
            /// If not a higlight/underline annotation, or transformations are not needed, it returns nil.
            /// Issue appeared in PSPDFKit 13.5.0
            /// - parameter annotation: Annotation to be transformed if needed
            func transformHighlightOrUnderlineRectsIfNeeded(annotation: PSPDFKit.Annotation) -> PSPDFKit.Annotation? {
                guard annotation is HighlightAnnotation || annotation is UnderlineAnnotation, let rects = annotation.rects, rects.count > 1 else { return nil }
                let isHighlight = annotation is HighlightAnnotation
                var workingRects = rects
                workingRects = mergeHighlightOrUnderlineRectsIfNeeded(workingRects)
                if isHighlight {
                    workingRects = trimOverlappingHighlightRectsIfNeeded(workingRects)
                }
                guard workingRects != rects else { return nil }
                return copyHighlightOrUnderlineAnnotation(isHighlight: isHighlight, from: annotation, with: workingRects)

                func mergeHighlightOrUnderlineRectsIfNeeded(_ rects: [CGRect]) -> [CGRect] {
                    // Check if there are gaps for sequential highlight/underline rects on the same line, and if so transform the annotation to eliminate them.
                    var mergedRects: [CGRect] = []
                    for rect in rects {
                        guard let previousRect = mergedRects.last, rect.minY == previousRect.minY, rect.height == previousRect.height else {
                            mergedRects.append(rect)
                            continue
                        }
                        let mergedRect = CGRect(x: previousRect.minX, y: previousRect.minY, width: rect.minX + rect.width - previousRect.minX, height: previousRect.height)
                        mergedRects.removeLast()
                        mergedRects.append(mergedRect)
                    }
                    return mergedRects
                }

                func trimOverlappingHighlightRectsIfNeeded(_ rects: [CGRect]) -> [CGRect] {
                    // Check if highlight rects for sequential lines overlap, and if so transform the annotation to trim the overlap equally between two rects.
                    var trimmedRects: [CGRect] = []
                    for currentRect in rects {
                        guard let previousRect = trimmedRects.last else {
                            trimmedRects.append(currentRect)
                            continue
                        }
                        let intersection = previousRect.intersection(currentRect)
                        guard intersection != .null else {
                            trimmedRects.append(currentRect)
                            continue
                        }
                        // Each rect is trimmed by half the intersection height, plus 0.25 to have a small gap between the lines.
                        let trim = (intersection.height / 2) + 0.25
                        let previousTrimmedRect = CGRect(x: previousRect.minX, y: previousRect.minY + trim, width: previousRect.width, height: previousRect.height - trim)
                        let currentTrimmedRect = CGRect(x: currentRect.minX, y: currentRect.minY, width: currentRect.width, height: currentRect.height - trim)
                        trimmedRects.removeLast()
                        trimmedRects.append(contentsOf: [previousTrimmedRect, currentTrimmedRect])
                    }
                    return trimmedRects
                }

                func copyHighlightOrUnderlineAnnotation(isHighlight: Bool, from annotation: PSPDFKit.Annotation, with rects: [CGRect]) -> Annotation {
                    let newAnnotation = isHighlight ? HighlightAnnotation() : UnderlineAnnotation()
                    newAnnotation.rects = rects
                    newAnnotation.boundingBox = AnnotationBoundingBoxCalculator.boundingBox(from: rects)
                    newAnnotation.alpha = annotation.alpha
                    newAnnotation.color = annotation.color
                    newAnnotation.blendMode = annotation.blendMode
                    newAnnotation.contents = annotation.contents
                    newAnnotation.pageIndex = annotation.pageIndex
                    return newAnnotation
                }
            }

            /// Splits annotation if it exceedes position limit. If it is within limit, it returns original annotation.
            /// - parameter annotation: Annotation to split
            /// - returns: Array with original annotation if limit was not exceeded. Otherwise array of new split annotations.
            func splitIfNeeded(annotation: PSPDFKit.Annotation) -> [PSPDFKit.Annotation] {
                if annotation is HighlightAnnotation || annotation is UnderlineAnnotation, let rects = annotation.rects, let splitRects = AnnotationSplitter.splitRectsIfNeeded(rects: rects) {
                    let isHighlight = annotation is HighlightAnnotation
                    return createHighlightOrUnderlineAnnotations(isHighlight: isHighlight, from: splitRects, original: annotation)
                }

                if let annotation = annotation as? InkAnnotation, let paths = annotation.lines, let splitPaths = AnnotationSplitter.splitPathsIfNeeded(paths: paths) {
                    return createInkAnnotations(from: splitPaths, original: annotation)
                }

                return [annotation]

                func createHighlightOrUnderlineAnnotations(isHighlight: Bool, from splitRects: [[CGRect]], original: Annotation) -> [Annotation] {
                    guard splitRects.count > 1 else { return [original] }
                    return splitRects.map { rects -> Annotation in
                        let new = isHighlight ? HighlightAnnotation() : UnderlineAnnotation()
                        new.rects = rects
                        new.boundingBox = AnnotationBoundingBoxCalculator.boundingBox(from: rects)
                        new.alpha = original.alpha
                        new.color = original.color
                        new.blendMode = original.blendMode
                        new.contents = original.contents
                        new.pageIndex = original.pageIndex
                        return new
                    }
                }

                func createInkAnnotations(from splitPaths: [[[DrawingPoint]]], original: InkAnnotation) -> [InkAnnotation] {
                    guard splitPaths.count > 1 else { return [original] }
                    return splitPaths.map { paths in
                        let new = InkAnnotation(lines: paths)
                        new.lineWidth = original.lineWidth
                        new.alpha = original.alpha
                        new.color = original.color
                        new.blendMode = original.blendMode
                        new.contents = original.contents
                        new.pageIndex = original.pageIndex
                        return new
                    }
                }
            }
        }

        func tool(from annotation: PSPDFKit.Annotation) -> PSPDFKit.Annotation.Tool? {
            if annotation is PSPDFKit.HighlightAnnotation {
                return .highlight
            }
            if annotation is PSPDFKit.NoteAnnotation {
                return .note
            }
            if annotation is PSPDFKit.SquareAnnotation {
                return .square
            }
            if annotation is PSPDFKit.InkAnnotation {
                return .ink
            }
            if annotation is PSPDFKit.UnderlineAnnotation {
                return .underline
            }
            if annotation is PSPDFKit.FreeTextAnnotation {
                return .freeText
            }
            return nil
        }

        func addUserAndKeyIfNeeded(to annotation: PSPDFKit.Annotation, in viewModel: ViewModel<PDFReaderActionHandler>) -> Bool {
            guard annotation.key == nil else { return false }
            // We use the displayName, but if this is empty we use the username, which is what would be presented anyway.
            // Since a username cannot be empty, we guarantee an non-empty annotation.user field.
            annotation.user = viewModel.state.displayName.isEmpty ? viewModel.state.username : viewModel.state.displayName
            annotation.customData = [
                AnnotationsConfig.keyKey: KeyGenerator.newKey,
                AnnotationsConfig.baseColorKey: annotation.baseColor
            ]
            return true
        }
    }

    private func change(annotation: PSPDFKit.Annotation, with changes: [String], in viewModel: ViewModel<PDFReaderActionHandler>) {
        guard !changes.isEmpty, let key = annotation.key else { return }
        let boundingBoxConverter = viewModel.state.document

        annotationPreviewController.store(
            for: annotation,
            parentKey: viewModel.state.key,
            libraryId: viewModel.state.library.identifier,
            appearance: viewModel.state.appearance,
            notify: true,
            deletingOtherAppearances: true
        )

        let hasChanges: (PdfAnnotationChanges) -> Bool = { pdfChanges in
            let rawPdfChanges = PdfAnnotationChanges.stringValues(from: pdfChanges)
            for change in changes {
                if rawPdfChanges.contains(change) {
                    return true
                }
            }
            return false
        }

        DDLogInfo("PDFReaderActionHandler: annotation changed - \(key); \(changes)")

        var requests: [DbRequest] = []

        if annotation.crossPagePart == .next {
            // Next page part of an annotation spanning a page break. Its properties are changed together with the first part, which stores them,
            // only its rects are stored separately.
            if hasChanges([.boundingBox, .rects]), let rects = AnnotationConverter.rects(from: annotation) {
                let request = EditAnnotationRectsDbRequest(
                    key: key,
                    libraryId: viewModel.state.library.identifier,
                    rects: rects,
                    isNextPagePart: true,
                    sortIndex: nil,
                    boundingBoxConverter: boundingBoxConverter
                )
                perform(writeRequests: [request]) { [weak self, weak viewModel] error in
                    guard let error, let self, let viewModel else { return }
                    DDLogError("PDFReaderActionHandler: can't update changed annotation next page part - \(error)")
                    update(viewModel: viewModel) { state in
                        state.error = .cantUpdateAnnotation
                    }
                }
            }
            return
        }

        let sortIndex = { AnnotationConverter.sortIndex(from: annotation, boundingBoxConverter: boundingBoxConverter) }

        if let inkAnnotation = annotation as? PSPDFKit.InkAnnotation {
            if hasChanges([.paths, .boundingBox]) {
                let paths = AnnotationConverter.paths(from: inkAnnotation)
                requests.append(
                    EditAnnotationPathsDbRequest(
                        key: key,
                        libraryId: viewModel.state.library.identifier,
                        paths: paths,
                        sortIndex: sortIndex(),
                        boundingBoxConverter: boundingBoxConverter
                    )
                )
            }

            if hasChanges(.lineWidth) {
                let values = [KeyBaseKeyPair(key: FieldKeys.Item.Annotation.Position.lineWidth, baseKey: FieldKeys.Item.Annotation.position): "\(inkAnnotation.lineWidth.rounded(to: 3))"]
                let request = EditItemFieldsDbRequest(key: key, libraryId: viewModel.state.library.identifier, fieldValues: values, dateParser: dateParser)
                requests.append(request)
            }
        } else if let textAnnotation = annotation as? PSPDFKit.FreeTextAnnotation {
            var editFontSize = hasChanges([.fontSize])
            // FreeTextAnnotation has only `boundingBox` change, not paired with paths or rects.
            if hasChanges([.boundingBox]), let rects = AnnotationConverter.rects(from: annotation) {
                requests.append(EditAnnotationRectsDbRequest(key: key, libraryId: viewModel.state.library.identifier, rects: rects, sortIndex: sortIndex(), boundingBoxConverter: boundingBoxConverter))
                // Font size may change due to the user resizing the bounding box, but it is not communicated properly in the PSPDFKit notification.
                // Therefore, we always edit font size in this case, even if it didn't change.
                editFontSize = true
            }

            if hasChanges([.rotation]) {
                requests.append(EditAnnotationRotationDbRequest(key: key, libraryId: viewModel.state.library.identifier, rotation: textAnnotation.rotation))
            }

            if editFontSize {
                let roundedFontSize = AnnotationsConfig.roundFreeTextAnnotationFontSize(textAnnotation.fontSize)
                requests.append(EditAnnotationFontSizeDbRequest(key: key, libraryId: viewModel.state.library.identifier, size: roundedFontSize))
            }
        } else if hasChanges([.boundingBox, .rects]), let rects = AnnotationConverter.rects(from: annotation) {
            requests.append(EditAnnotationRectsDbRequest(key: key, libraryId: viewModel.state.library.identifier, rects: rects, sortIndex: sortIndex(), boundingBoxConverter: boundingBoxConverter))
        }

        if hasChanges(.color) {
            let values = [KeyBaseKeyPair(key: FieldKeys.Item.Annotation.color, baseKey: nil): annotation.baseColor]
            let request = EditItemFieldsDbRequest(key: key, libraryId: viewModel.state.library.identifier, fieldValues: values, dateParser: dateParser)
            requests.append(request)
        }

        if hasChanges(.contents) {
            let values = [KeyBaseKeyPair(key: FieldKeys.Item.Annotation.comment, baseKey: nil): annotation.contents ?? ""]
            let request = EditItemFieldsDbRequest(key: key, libraryId: viewModel.state.library.identifier, fieldValues: values, dateParser: dateParser)
            requests.append(request)
        }

        guard !requests.isEmpty else { return }

        perform(writeRequests: requests) { [weak self, weak viewModel] error in
            guard let error, let self, let viewModel else { return }

            DDLogError("PDFReaderActionHandler: can't update changed annotations - \(error)")

            update(viewModel: viewModel) { state in
                state.error = .cantUpdateAnnotation
            }
        }
    }

    /// Updates annotations based on removals from PSPDFKit document.
    /// - parameter annotations: Annotations that were removed from the document.
    /// - parameter isUndoOrRedo: `true` if annotations were removed by undo or redo.
    /// - parameter viewModel: ViewModel.
    private func remove(annotations: [PSPDFKit.Annotation], isUndoOrRedo: Bool, in viewModel: ViewModel<PDFReaderActionHandler>) {
        // An annotation spanning a page break is represented by two document annotations, which have to be removed together. PSPDFKit can remove just one of them
        // (e.g. selected part deleted with keyboard), in that case the other part is removed as well.
        let document = viewModel.state.document
        let remainingParts = annotations.compactMap({ annotation -> PSPDFKit.Annotation? in
            guard let otherPart = otherCrossPagePart(of: annotation, in: annotations, pageCount: document.pageCount),
                  !annotations.contains(where: { $0 === otherPart })
            else { return nil }
            return otherPart
        })
        if !remainingParts.isEmpty {
            removeTogether(removedParts: annotations, remainingParts: remainingParts, isUndoOrRedo: isUndoOrRedo, document: document, viewModel: viewModel)
            // Database is updated when the removal of all parts is observed.
            return
        }

        // Parts of an annotation spanning a page break share the key.
        var keys: [String] = []
        for annotation in annotations {
            guard let key = annotation.key, !keys.contains(key) else { continue }
            keys.append(key)
        }

        // Removed annotations disappear from sidebars, so their previews don't need to be refreshed.
        annotationPreviewController.delete(annotations: annotations, parentKey: viewModel.state.key, libraryId: viewModel.state.library.identifier, notify: false)

        DDLogInfo("PDFReaderActionHandler: annotations deleted - \(annotations.map({ "\(type(of: $0));key=\($0.key ?? "nil");" }))")

        guard !keys.isEmpty else { return }

        let request = MarkObjectsAsDeletedDbRequest<RItem>(keys: keys, libraryId: viewModel.state.library.identifier)
        perform(request: request) { [weak self, weak viewModel] error in
            guard let self, let viewModel, let error else { return }

            DDLogError("PDFReaderActionHandler: can't remove annotations \(keys) - \(error)")

            update(viewModel: viewModel) { state in
                state.error = .cantDeleteAnnotation
            }
        }
    }

    /// Removes remaining parts of annotations spanning a page break, which were partially removed from the document. If possible, the partial removal is reverted and
    /// all parts are removed in a single undo command, so that undo restores the whole annotation.
    /// - parameter removedParts: Annotations removed from the document.
    /// - parameter remainingParts: Other parts of removed annotations spanning a page break, which are still in the document.
    /// - parameter isUndoOrRedo: `true` if `removedParts` were removed by undo or redo.
    private func removeTogether(
        removedParts: [PSPDFKit.Annotation],
        remainingParts: [PSPDFKit.Annotation],
        isUndoOrRedo: Bool,
        document: PSPDFKit.Document,
        viewModel: ViewModel<PDFReaderActionHandler>
    ) {
        DDLogInfo("PDFReaderActionHandler: removing remaining parts of annotations spanning a page break - \(remainingParts.map({ $0.key ?? "nil" }))")
        let undoManager = document.undoController.undoManager

        // The partial removal was recorded by PSPDFKit as the last undo command, unless it was performed by undo/redo itself.
        guard !isUndoOrRedo, undoManager.canUndo else {
            // Can't be regrouped, just remove remaining parts without recording an undo command.
            undoManager.disableUndoRegistration()
            removeAllowingReadOnly(remainingParts)
            undoManager.enableUndoRegistration()
            return
        }

        // Revert the partial removal, without observing it, by performing last undo. This also removes the undo command from the stack.
        pdfDisposeBag = DisposeBag()
        undoManager.disableUndoRegistration()
        undoManager.undo()
        undoManager.enableUndoRegistration()
        observeDocument(in: viewModel)

        // Collect removed annotations, as they are in the document after the revert, with all parts of annotations spanning a page break.
        var toRemove: [PSPDFKit.Annotation] = []
        var processedKeys: Set<String> = []
        for annotation in removedParts {
            let key = annotation.key ?? annotation.uuid
            guard !processedKeys.contains(key) else { continue }
            processedKeys.insert(key)
            if annotation.crossPagePart != nil, let databaseAnnotation = viewModel.state.annotation(for: PDFReaderAnnotationKey(key: key, type: .database)) {
                toRemove.append(contentsOf: pdfAnnotations(for: databaseAnnotation, pageCount: document.pageCount))
            } else if let documentAnnotation = annotationProvider?.annotation(at: annotation.pageIndex, with: key) {
                toRemove.append(documentAnnotation)
            }
        }
        guard !toRemove.isEmpty else {
            DDLogWarn("PDFReaderActionHandler: can't find reverted annotations to remove together")
            return
        }

        // Record removal of all parts as a single undo command. Its notification updates the database.
        document.undoController.recordCommand(named: nil, removing: toRemove) {
            removeAllowingReadOnly(toRemove)
        }

        func removeAllowingReadOnly(_ annotations: [PSPDFKit.Annotation]) {
            for annotation in annotations where annotation.flags.contains(.readOnly) {
                annotation.flags.remove(.readOnly)
            }
            document.remove(annotations: annotations, options: nil)
        }
    }

    // MARK: - Initial load

    private func prepareDocumentProvider(in viewModel: ViewModel<PDFReaderActionHandler>) {
        let libraryId = viewModel.state.library.identifier
        let attachmentKey = viewModel.state.key
        let documentMD5: String?
        do {
            let item = try dbStorage.perform(request: ReadItemDbRequest(libraryId: libraryId, key: attachmentKey), on: .main)
            let changed: Bool?
            (documentMD5, _, changed) = checkWhetherMd5Changed(forItem: item, andUpdateViewModel: viewModel)
            if changed == true {
                DDLogWarn("PDFReaderActionHandler: MD5 has changed, before PDF was loaded")
                return
            }
        } catch {
            DDLogError("PDFReaderActionHandler: failed to load item: \(error)")
            update(viewModel: viewModel) { state in
                state.error = (error as? PDFReaderState.Error) ?? .unknownLoading
            }
            return
        }

        guard viewModel.state.documentMD5Changed != true, viewModel.state.error == nil else { return }
        viewModel.state.document.didCreateDocumentProviderBlock = { [weak self, weak viewModel] documentProvider in
            guard let self, let viewModel, let fileAnnotationProvider = documentProvider.annotationManager.fileAnnotationProvider else { return }
            let provider = PDFReaderAnnotationProvider(
                documentProvider: documentProvider,
                fileAnnotationProvider: fileAnnotationProvider,
                dbStorage: dbStorage,
                dbQueue: backgroundQueue,
                attachmentKey: viewModel.state.key,
                libraryId: viewModel.state.library.identifier,
                userId: viewModel.state.userId,
                username: viewModel.state.username,
                documentPageCount: viewModel.state.document.pageCount,
                metadataEditable: viewModel.state.library.metadataEditable,
                boundingBoxConverter: viewModel.state.document,
                appearance: viewModel.state.appearance
            )
            provider.pdfReaderAnnotationProviderDelegate = self
            provider.loadDocumentAnnotationsDatabaseCache(documentMD5: documentMD5)
            annotationProvider = provider
            documentProvider.annotationManager.annotationProviders = [provider]
        }
    }

    /// Loads annotations from DB, converts them to Zotero annotations and adds matching PSPDFKit annotations to document.
    private func loadDocumentData(in viewModel: ViewModel<PDFReaderActionHandler>) {
        guard viewModel.state.documentMD5Changed != true else { return }
        do {
            guard viewModel.state.document.pageCount > 0 else { throw PDFReaderState.Error.documentEmpty }
            let boundingBoxConverter = viewModel.state.document

            let startTime = CFAbsoluteTimeGetCurrent()

            let key = viewModel.state.key
            let (item, liveAnnotations, storedPage, lastReadAloudPosition) = try loadItemAnnotationsAndPage(for: key, libraryId: viewModel.state.library.identifier)

            let (library, libraryToken) = try viewModel.state.library.identifier.observe(in: dbStorage, changes: { [weak self, weak viewModel] library in
                guard let self, let viewModel else { return }
                observe(library: library, viewModel: viewModel, handler: self)
            })
            let itemToken = observe(item: item, viewModel: viewModel)
            let token = observe(items: liveAnnotations, viewModel: viewModel)
            let databaseAnnotations = liveAnnotations.freeze()
            let databaseAnnotationCount = databaseAnnotations.count

            let loadDocumentAnnotationsStartTime = CFAbsoluteTimeGetCurrent()

            let documentAnnotations = annotationProvider?.results
            let documentAnnotationCount = documentAnnotations?.count ?? 0

            let annotationPages = readAnnotationPages(attachmentKey: key, libraryId: viewModel.state.library.identifier, refreshRealm: true)

            let defaultAnnotationPageLabelStartTime = CFAbsoluteTimeGetCurrent()
            let defaultAnnotationPageLabel: DefaultAnnotationPageLabel = .read(attachmentKey: key, libraryId: library.identifier, dbStorage: dbStorage, queue: .main)
            let preselectedDataStartTime = CFAbsoluteTimeGetCurrent()
            let (page, selectedData) = preselectedData(databaseAnnotations: databaseAnnotations, storedPage: storedPage, boundingBoxConverter: boundingBoxConverter, in: viewModel)

            let endTime = CFAbsoluteTimeGetCurrent()

            pdfThumbnailController.start(forKey: key, libraryId: library.identifier)
            lastReadWatcher.submit(key: key, libraryId: library.identifier, date: Date())

            update(viewModel: viewModel) { state in
                state.library = library
                state.libraryToken = libraryToken
                state.databaseAnnotations = databaseAnnotations
                state.defaultAnnotationPageLabel = defaultAnnotationPageLabel
                state.annotationsSource = PDFAnnotationsSource(
                    documentAnnotations: documentAnnotations,
                    documentAnnotationKeys: annotationProvider?.keys ?? [],
                    documentAnnotationUniqueBaseColors: annotationProvider?.uniqueBaseColors ?? [],
                    displayName: state.displayName,
                    username: state.username
                )
                state.annotationPages = annotationPages
                state.visiblePage = page
                state.lastReadAloudPosition = lastReadAloudPosition
                state.token = token
                state.itemToken = itemToken
                // Since no sidebar annotations view controller has been initialized yet, the annotations changes will result in a no-op.
                state.changes = [.visiblePage, .annotations, .initialDataLoaded, .lastReadAloudPosition]
                state.initialPage = nil

                if let (key, location) = selectedData {
                    state.selectedAnnotationKey = key
                    state.focusDocumentLocation = location
                }
            }
            annotationProvider?.setVisiblePage(PageIndex(page))

            DDLogInfo("PDFReaderActionHandler: loaded PDF with \(viewModel.state.document.pageCount) pages, \(documentAnnotationCount) document annotations, \(databaseAnnotationCount) zotero annotations")
            var timeLog = "PDFReaderActionHandler: total time \(endTime - startTime)"
            timeLog += ", initial loading: \(loadDocumentAnnotationsStartTime - startTime)"
            timeLog += ", load all annotations: \(defaultAnnotationPageLabelStartTime - loadDocumentAnnotationsStartTime)"
            timeLog += ", default annotation page label: \(preselectedDataStartTime - defaultAnnotationPageLabelStartTime)"
            timeLog += ", preselected data: \(endTime - preselectedDataStartTime)"
            timeLog += ", default annotation page label: \(endTime - defaultAnnotationPageLabelStartTime)"
            DDLogInfo(DDLogMessageFormat(stringLiteral: timeLog))

            observeDocument(in: viewModel)
        } catch let error {
            DDLogError("PDFReaderActionHandler: failed to load PDF: \(error)")
            update(viewModel: viewModel) { state in
                state.error = (error as? PDFReaderState.Error) ?? .unknownLoading
            }
        }

        func observe(library: Library, viewModel: ViewModel<PDFReaderActionHandler>, handler: PDFReaderActionHandler) {
            handler.annotationProvider?.update(metadataEditable: library.metadataEditable)
            handler.update(viewModel: viewModel) { state in
                if state.selectedAnnotationKey != nil {
                    state.selectedAnnotationKey = nil
                    state.selectionFromDocument = true
                    state.changes = [.selection, .selectionDeletion]
                }
                state.library = library
                state.changes.insert(.library)
            }
        }

        func observe(items: Results<RItem>, viewModel: ViewModel<PDFReaderActionHandler>) -> NotificationToken {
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

        func observe(item: RItem, viewModel: ViewModel<PDFReaderActionHandler>) -> NotificationToken {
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

        func loadItemAnnotationsAndPage(for key: String, libraryId: LibraryIdentifier) throws -> (RItem, Results<RItem>, Int, ReadAloudResumePosition?) {
            var results: Results<RItem>!
            var documentData: ReadDocumentDataDbRequest.Response!
            var item: RItem!

            try dbStorage.perform(on: .main, with: { coordinator in
                item = try coordinator.perform(request: ReadItemDbRequest(libraryId: libraryId, key: key))
                documentData = try coordinator.perform(request: ReadDocumentDataDbRequest(attachmentKey: key, libraryId: libraryId, defaultPageValue: "0"))
                results = try coordinator.perform(request: ReadAnnotationsDbRequest(attachmentKey: key, libraryId: libraryId, page: nil))
            })

            guard let page = Int(documentData.page) else {
                throw PDFReaderState.Error.pageNotInt
            }

            return (item, results, page, documentData.lastReadAloudPosition)
        }
    }

    @discardableResult
    private func checkWhetherMd5Changed(forItem item: RItem, andUpdateViewModel viewModel: ViewModel<PDFReaderActionHandler>) -> (documentMD5: String?, backendMD5: String?, changed: Bool?) {
        var documentMD5: String?
        if let documentURL = viewModel.state.document.fileURL {
            documentMD5 = cachedMD5(from: documentURL, using: fileStorage.fileManager)
        }
        let backendMD5 = !item.backendMd5.isEmpty ? item.backendMd5 : nil
        guard let documentMD5, let backendMD5 else {
            update(viewModel: viewModel) { state in
                state.documentMD5Changed = nil
            }
            return (documentMD5: documentMD5, backendMD5: backendMD5, changed: nil)
        }
        guard backendMD5 != documentMD5 else {
            update(viewModel: viewModel) { state in
                state.documentMD5Changed = false
            }
            return (documentMD5: documentMD5, backendMD5: backendMD5, changed: false)
        }
        deleteDocumentAnnotationsCache(for: viewModel.state.key, libraryId: viewModel.state.library.identifier)
        annotationPreviewController.deleteAll(parentKey: viewModel.state.key, libraryId: viewModel.state.library.identifier)
        pdfThumbnailController.deleteAll(forKey: viewModel.state.key, libraryId: viewModel.state.library.identifier)
        update(viewModel: viewModel) { state in
            state.documentMD5Changed = true
            state.changes = .md5
        }
        return (documentMD5: documentMD5, backendMD5: backendMD5, changed: true)

        func deleteDocumentAnnotationsCache(for key: String, libraryId: LibraryIdentifier) {
            let request = DeleteDocumentAnnotationsCacheDbRequest(attachmentKey: key, libraryId: libraryId)
            perform(request: request) { error in
                guard let error else { return }
                DDLogError("PDFReaderActionHandler: failed to delete document annotations cache - \(error)")
            }
        }
    }

    private func readAnnotationPages(attachmentKey: String, libraryId: LibraryIdentifier, refreshRealm: Bool) -> IndexSet {
        do {
            return try dbStorage.perform(request: ReadAnnotationPagesDbRequest(attachmentKey: attachmentKey, libraryId: libraryId), on: .main, refreshRealm: refreshRealm)
        } catch {
            DDLogError("PDFReaderActionHandler: failed to read annotation pages - \(error)")
            return IndexSet()
        }
    }

    private func preselectedData(
        databaseAnnotations: Results<RItem>,
        storedPage: Int,
        boundingBoxConverter: AnnotationBoundingBoxConverter,
        in viewModel: ViewModel<PDFReaderActionHandler>
    ) -> (Int, (PDFReaderAnnotationKey, AnnotationDocumentLocation)?) {
        if let key = viewModel.state.selectedAnnotationKey, let item = databaseAnnotations.filter(.key(key.key)).first, let annotation = PDFDatabaseAnnotation(item: item) {
            let page = annotation._page ?? storedPage
            let boundingBox = annotation.boundingBox(boundingBoxConverter: boundingBoxConverter)
            return (page, (key, (page, boundingBox)))
        }

        if let initialPage = viewModel.state.initialPage, initialPage >= 0 && initialPage < viewModel.state.document.pageCount {
            return (initialPage, nil)
        }

        if storedPage >= 0 && storedPage < viewModel.state.document.pageCount {
            return (storedPage, nil)
        }

        return (Int(viewModel.state.document.pageCount - 1), nil)
    }

    private func observeDocument(in viewModel: ViewModel<PDFReaderActionHandler>) {
        let nextBlock: (Notification) -> Void = { [weak self, weak viewModel] notification in
            guard let self, let viewModel else { return }
            processAnnotationObserving(handler: self, notification: notification, viewModel: viewModel)
        }

        NotificationCenter.default.rx
            .notification(.PSPDFAnnotationChanged)
            .subscribe(onNext: nextBlock)
            .disposed(by: pdfDisposeBag)

        NotificationCenter.default.rx
            .notification(.PSPDFAnnotationsAdded)
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: nextBlock)
            .disposed(by: pdfDisposeBag)

        NotificationCenter.default.rx
            .notification(.PSPDFAnnotationsRemoved)
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: nextBlock)
            .disposed(by: pdfDisposeBag)

        func processAnnotationObserving(handler: PDFReaderActionHandler, notification: Notification, viewModel: ViewModel<PDFReaderActionHandler>) {
            guard isNotification(notification, from: viewModel.state.document) else { return }
            // Notification is observed synchronously, so it's possible to check whether it was caused by undo/redo.
            let undoManager = viewModel.state.document.undoController.undoManager
            let isUndoOrRedo = undoManager.isUndoing || undoManager.isRedoing
            // The document is ahead of the database from now until the change is written, so that database changes don't overwrite it in the meantime.
            // Changes of flags only are not written, they would just skip database changes made meanwhile (e.g. by another reader) without applying them later.
            let isFlagsOnlyChange = notification.name == .PSPDFAnnotationChanged && notification.userInfo?[PSPDFAnnotationChangedNotificationKeyPathKey] as? [String] == ["flags"]
            let keys = isFlagsOnlyChange ? [] : ((notification.object as? PSPDFKit.Annotation).map({ [$0] }) ?? (notification.object as? [PSPDFKit.Annotation]) ?? []).compactMap({ $0.key })
            handler.beginDocumentWrites(keys: keys)

            // TODO: Improve this if PSPDFKit allows more control for automatic command recording, e.g. by providing a detached recorder
            // Delay handling of notifications until next main run loop iteration, so they have completely recorded their undo command.
            DispatchQueue.main.async { [weak handler, weak viewModel] in
                guard let handler, let viewModel else { return }
                // Writes of debounced changes are finished when they are written.
                var finishWrites = true
                defer {
                    if finishWrites {
                        handler.finishDocumentWrites(keys: keys)
                    }
                }

                switch notification.name {
                case .PSPDFAnnotationChanged:
                    guard let annotation = notification.object as? PSPDFKit.Annotation else { return }

                    if let changes = notification.userInfo?[PSPDFAnnotationChangedNotificationKeyPathKey] as? [String] {
                        if let freeTextAnnotation = annotation as? PSPDFKit.FreeTextAnnotation, let key = annotation.key {
                            if changes.contains("rotation") {
                                // Debounce these notifications because FreeTextAnnotation rotation change spams these annotations in milliseconds
                                // and it looks bad in sidebar while it's also unnecessary cpu burden.
                                finishWrites = false
                                if handler.debouncedFreeTextAnnotationAndChangesByKey[key] != nil {
                                    // Replaced change is written together with this one.
                                    handler.finishDocumentWrites(keys: [key])
                                }
                                let disposeBag = DisposeBag()
                                handler.freeTextAnnotationRotationDebounceDisposeBagByKey[key] = disposeBag
                                handler.debouncedFreeTextAnnotationAndChangesByKey[key] = (changes, freeTextAnnotation)
                                Single<Int>.timer(.milliseconds(100), scheduler: MainScheduler.instance)
                                    .subscribe(onSuccess: { [weak handler, weak viewModel] _ in
                                        guard let handler, let viewModel else { return }
                                        handler.freeTextAnnotationRotationDebounceDisposeBagByKey[key] = nil
                                        if let (changes, annotation) = handler.debouncedFreeTextAnnotationAndChangesByKey[key] {
                                            handler.debouncedFreeTextAnnotationAndChangesByKey[key] = nil
                                            handler.change(annotation: annotation, with: changes, in: viewModel)
                                            handler.finishDocumentWrites(keys: [key])
                                        }
                                    })
                                    .disposed(by: disposeBag)
                            } else {
                                handler.freeTextAnnotationRotationDebounceDisposeBagByKey[key] = nil
                                if let (changes, annotation) = handler.debouncedFreeTextAnnotationAndChangesByKey[key] {
                                    handler.debouncedFreeTextAnnotationAndChangesByKey[key] = nil
                                    handler.change(annotation: annotation, with: changes, in: viewModel)
                                    handler.finishDocumentWrites(keys: [key])
                                }
                                handler.change(annotation: annotation, with: changes, in: viewModel)
                            }
                        } else if changes != ["flags"] {
                            // Changes that only alter annotation flags, e.g. hidden or locked, are ignored, as those shouldn't affect neither database annotations, nor annotation previews.
                            handler.change(annotation: annotation, with: changes, in: viewModel)
                        }
                    } else if annotation is PSPDFKit.InkAnnotation, notification.userInfo?["com.pspdfkit.sourceDrawLayer"] != nil {
                        let changes = PdfAnnotationChanges.stringValues(from: [.boundingBox, .paths])
                        handler.change(annotation: annotation, with: changes, in: viewModel)
                    }

                case .PSPDFAnnotationsAdded:
                    guard let annotations = notification.object as? [PSPDFKit.Annotation] else { return }
                    handler.add(annotations: annotations, in: viewModel)

                case .PSPDFAnnotationsRemoved:
                    guard let annotations = notification.object as? [PSPDFKit.Annotation] else { return }
                    handler.remove(annotations: annotations, isUndoOrRedo: isUndoOrRedo, in: viewModel)

                default:
                    break
                }
            }

            handler.update(viewModel: viewModel) { state in
                state.pdfNotification = notification
            }

            func isNotification(_ notification: Notification, from document: PSPDFKit.Document) -> Bool {
                guard let annotation = (notification.object as? PSPDFKit.Annotation) ?? (notification.object as? [PSPDFKit.Annotation])?.first else { return false }
                // Readers of the same file have separate, but equal document instances, so documents are compared by identity.
                return annotation.document === document
            }
        }
    }

    // MARK: - Translate sync (db) changes to PDF document

    private func update(objects: Results<RItem>, deletions: [Int], insertions: [Int], modifications: [Int], viewModel: ViewModel<PDFReaderActionHandler>) {
        guard let databaseAnnotations = viewModel.state.databaseAnnotations else { return }
        let boundingBoxConverter = viewModel.state.document
        let pageCount = viewModel.state.document.pageCount

        DDLogInfo("PDFReaderActionHandler: database annotation changed")

        // Annotations are sorted by sort index, an annotation whose sort index changed is reported as deleted and inserted.
        let insertedKeys = Set(insertions.compactMap({ $0 < objects.count ? objects[$0].key : nil }))
        let movedDeletions = deletions.filter({ $0 < databaseAnnotations.count && insertedKeys.contains(databaseAnnotations[$0].key) })
        let movedKeys = Set(movedDeletions.map({ databaseAnnotations[$0].key }))
        let deletions = deletions.filter({ !movedDeletions.contains($0) })
        let insertions = insertions.filter({ $0 >= objects.count || !movedKeys.contains(objects[$0].key) })
        let modifications = modifications + movedDeletions.filter({ !modifications.contains($0) })

        var texts = viewModel.state.texts
        var comments = viewModel.state.comments
        var selectKey: PDFReaderAnnotationKey?
        var selectionDeleted = false
        // Update database keys based on realm notification
        var updatedKeys: [PDFReaderAnnotationKey] = []
        // Collect modified, deleted and inserted annotations to update the `Document`
        // Document annotations with their database annotation.
        var updatedPdfAnnotations: [(PSPDFKit.Annotation, PDFDatabaseAnnotation, isSyncChange: Bool)] = []
        var deletedPdfAnnotations: [PSPDFKit.Annotation] = []
        var insertedPdfAnnotations: [PSPDFKit.Annotation] = []
        // Keys of cached previews of annotations which are not loaded in the document, but changed remotely.
        var outdatedPreviewKeys: Set<String> = []
        // Keys of cached previews of annotations which are not loaded in the document, but were deleted.
        var removedPreviewKeys: Set<String> = []
        var shouldRecomputeDefaultAnnotationPageLabel = false
        var affectedThumbnailPages: Set<Int> = []

        // Check which annotations changed and update `Document`
        // Modifications are indexed by the previously observed items
        for index in modifications {
            if index >= databaseAnnotations.count {
                DDLogWarn("PDFReaderActionHandler: tried modifying index out of bounds! keys.count=\(databaseAnnotations.count); index=\(index); deletions=\(deletions); insertions=\(insertions); modifications=\(modifications)")
                continue
            }

            let oldItem = databaseAnnotations[index]
            let key = PDFReaderAnnotationKey(key: oldItem.key, type: .database)
            guard let item = objects.filter(.key(key.key)).first else { continue }
            let oldAnnotation = PDFDatabaseAnnotation(item: oldItem)
            if let oldAnnotation {
                affectedThumbnailPages.formUnion(oldAnnotation.pages)
            }

            let newPageLabel = item.fields.filter(.key(FieldKeys.Item.Annotation.pageLabel)).first?.value
            let oldPageLabel = oldItem.fields.filter(.key(FieldKeys.Item.Annotation.pageLabel)).first?.value
            if newPageLabel != oldPageLabel {
                shouldRecomputeDefaultAnnotationPageLabel = true
            }

            guard item.changeType != .syncResponse, let annotation = PDFDatabaseAnnotation(item: item) else { continue }
            affectedThumbnailPages.formUnion(annotation.pages)
            // User changes made in this document are written while the document is already ahead of the database, so they are not applied back.
            // Other user changes (e.g. made in reading mode) are applied, as far as they differ from the document.
            let isWrittenFromDocument = item.changeType == .user && hasPendingDocumentWrites(key: key.key)

            if canUpdate(key: key, item: item, at: index, viewModel: viewModel) {
                DDLogInfo("PDFReaderActionHandler: update key \(key)")
                updatedKeys.append(key)

                if !isWrittenFromDocument {
                    updateTextAndCommentCacheIfNeeded(annotation: annotation, oldAnnotation: oldAnnotation, isRemoteChange: item.changeType == .sync)
                }
            }

            guard !isWrittenFromDocument else { continue }
            let oldPages = oldAnnotation?.pages ?? [annotation.page]
            if oldPages != annotation.pages || (oldAnnotation.map({ $0.type != annotation.type }) ?? false) {
                // Annotation moved to different pages, started or stopped spanning a page break, or changed type (e.g. highlight to underline, which
                // is a different document annotation class). Its document annotations need to be replaced.
                DDLogInfo("PDFReaderActionHandler: replace PDF annotation")
                deletedPdfAnnotations.append(contentsOf: pdfAnnotations(for: oldAnnotation ?? annotation, pageCount: pageCount))
                insertedPdfAnnotations.append(contentsOf: AnnotationConverter.annotations(
                    from: annotation,
                    type: .zotero,
                    appearance: viewModel.state.appearance,
                    currentUserId: viewModel.state.userId,
                    library: viewModel.state.library,
                    displayName: viewModel.state.displayName,
                    username: viewModel.state.username,
                    documentPageCount: pageCount,
                    boundingBoxConverter: boundingBoxConverter
                ))
                continue
            }
            // Annotations of pages which are not loaded yet are read from the database when their page is loaded, so they are not loaded just to be updated.
            let partAnnotations = pdfAnnotations(for: annotation, pageCount: pageCount, loadingPages: false)
            guard !partAnnotations.isEmpty else {
                // Their cached previews are outdated though, they are deleted to be rendered again when requested. Another reader that made a user change
                // stores the new preview itself.
                if item.changeType == .sync, annotation.type.hasPreview {
                    outdatedPreviewKeys.insert(annotation.key)
                }
                continue
            }
            DDLogInfo("PDFReaderActionHandler: update PDF annotation")
            for pdfAnnotation in partAnnotations {
                updatedPdfAnnotations.append((pdfAnnotation, annotation, item.changeType == .sync))
            }
        }

        var shouldCancelUpdate = false

        // Find `Document` annotations to be removed from document
        // Modifications are indexed by the previously observed items
        for index in deletions.reversed() {
            if index >= databaseAnnotations.count {
                DDLogWarn("PDFReaderActionHandler: tried removing index out of bounds! keys.count=\(databaseAnnotations.count); index=\(index); deletions=\(deletions); insertions=\(insertions); modifications=\(modifications)")
                shouldCancelUpdate = true
                break
            }

            let key = PDFReaderAnnotationKey(key: databaseAnnotations[index].key, type: .database)
            DDLogInfo("PDFReaderActionHandler: delete key \(key)")

            if viewModel.state.selectedAnnotationKey == key {
                DDLogInfo("PDFReaderActionHandler: deleted selected annotation")
                selectionDeleted = true
            }

            shouldRecomputeDefaultAnnotationPageLabel = true

            guard let oldAnnotation = PDFDatabaseAnnotation(item: databaseAnnotations[index]) else { continue }
            affectedThumbnailPages.formUnion(oldAnnotation.pages)

            // Annotations removed from this document are not in it anymore, and pages which are not loaded yet read only remaining annotations from the database.
            let partAnnotations = pdfAnnotations(for: oldAnnotation, pageCount: pageCount, loadingPages: false)
            guard !partAnnotations.isEmpty else {
                // Their cached previews still need to be deleted, which does nothing if this reader removed them.
                if oldAnnotation.type.hasPreview {
                    removedPreviewKeys.insert(oldAnnotation.key)
                }
                continue
            }
            DDLogInfo("PDFReaderActionHandler: delete PDF annotation")
            deletedPdfAnnotations.append(contentsOf: partAnnotations)
        }

        if shouldCancelUpdate {
            return
        }

        // Create `PSPDFKit.Annotation`s which need to be added to the `Document`
        // Keys for insertions are indexed by the currently observed items
        for index in insertions {
            if index >= objects.count {
                DDLogWarn("PDFReaderActionHandler: tried inserting index out of bounds! keys.count=\(objects.count); index=\(index); deletions=\(deletions); insertions=\(insertions); modifications=\(modifications)")
                shouldCancelUpdate = true
                break
            }

            let item = objects[index]
            DDLogInfo("PDFReaderActionHandler: insert key \(item.key)")

            guard let annotation = PDFDatabaseAnnotation(item: item) else {
                DDLogWarn("PDFReaderActionHandler: tried inserting unsupported annotation (\(item.annotationType))! keys.count=\(objects.count); index=\(index); deletions=\(deletions); insertions=\(insertions); modifications=\(modifications)")
                shouldCancelUpdate = true
                break
            }
            affectedThumbnailPages.formUnion(annotation.pages)
            guard annotation.page >= 0, annotation.page < viewModel.state.document.pageCount else {
                DDLogWarn("PDFReaderActionHandler: tried inserting page (\(annotation.page)) outside of document page count (\(viewModel.state.document.pageCount)); \(annotation.key); \(viewModel.state.key)")
                continue
            }

            // An annotation which is being written from this document (created, or re-added by undo) is in the document already, or was removed from it
            // again in the meantime.
            guard !hasPendingDocumentWrites(key: item.key) else { continue }

            // Annotations created in this document are in it already. Others (remote changes, annotations created in reading mode) are added, also
            // only the parts which are missing, in case a page loaded them from the database already. Checked before looking the annotation up, which
            // loads its pages from the database.
            let wasCreatedInDocument = annotationProvider?.annotationIfLoaded(at: PageIndex(annotation.page), with: item.key) != nil
            let existingPages = Set(pdfAnnotations(for: annotation, pageCount: pageCount).map({ Int($0.pageIndex) }))
            if !existingPages.isEmpty {
                if item.changeType == .user && wasCreatedInDocument {
                    // Select newly created annotation if needed
                    let sidebarVisible = delegate?.isSidebarVisible ?? false
                    let isNote = annotation.type == .note
                    if !viewModel.state.sidebarEditingEnabled && (sidebarVisible || isNote) {
                        selectKey = PDFReaderAnnotationKey(key: item.key, type: .database)
                        DDLogInfo("PDFReaderActionHandler: select new annotation")
                    }
                }
                if existingPages.count == annotation.pages.filter({ $0 < Int(pageCount) }).count {
                    continue
                }
            }

            let partAnnotations = AnnotationConverter.annotations(
                from: annotation,
                type: .zotero,
                appearance: viewModel.state.appearance,
                currentUserId: viewModel.state.userId,
                library: viewModel.state.library,
                displayName: viewModel.state.displayName,
                username: viewModel.state.username,
                documentPageCount: pageCount,
                boundingBoxConverter: boundingBoxConverter
            )
            insertedPdfAnnotations.append(contentsOf: partAnnotations.filter({ !existingPages.contains(Int($0.pageIndex)) }))
            if annotation.pageLabel != viewModel.state.defaultAnnotationPageLabel.label(for: annotation.page) {
                shouldRecomputeDefaultAnnotationPageLabel = true
            }

            DDLogInfo("PDFReaderActionHandler: insert PDF annotation")
        }

        if shouldCancelUpdate {
            return
        }

        let hasReaderRelevantChanges = !updatedKeys.isEmpty ||
                                       !deletions.isEmpty ||
                                       !insertions.isEmpty ||
                                       !updatedPdfAnnotations.isEmpty ||
                                       !deletedPdfAnnotations.isEmpty ||
                                       !insertedPdfAnnotations.isEmpty ||
                                       !outdatedPreviewKeys.isEmpty ||
                                       !removedPreviewKeys.isEmpty ||
                                       shouldRecomputeDefaultAnnotationPageLabel ||
                                       selectionDeleted ||
                                       selectKey != nil
        guard hasReaderRelevantChanges else {
            update(viewModel: viewModel, notifyListeners: false) { state in
                state.databaseAnnotations = objects.freeze()
            }
            return
        }

        let annotationPages = readAnnotationPages(attachmentKey: viewModel.state.key, libraryId: viewModel.state.library.identifier, refreshRealm: false)

        let defaultAnnotationPageLabel: DefaultAnnotationPageLabel? = shouldRecomputeDefaultAnnotationPageLabel ? .read(
            attachmentKey: viewModel.state.key,
            libraryId: viewModel.state.library.identifier,
            dbStorage: dbStorage,
            queue: .main
        ) : nil

        // Comment which is being edited in this reader is not overwritten in the `Document`, its cache is kept by `canUpdate`.
        let editedCommentKey = viewModel.state.selectedAnnotationCommentActive ? viewModel.state.selectedAnnotationKey?.key : nil
        // Temporarily disable PDF notifications, because these changes were made by sync, in reading mode or in another reader, and they don't need
        // to be translated back to the database.
        pdfDisposeBag = DisposeBag()
        // Update annotations in `Document`
        for (pdfAnnotation, annotation, isSyncChange) in updatedPdfAnnotations {
            update(
                pdfAnnotation: pdfAnnotation,
                with: annotation,
                parentKey: viewModel.state.key,
                libraryId: viewModel.state.library.identifier,
                appearance: viewModel.state.appearance,
                boundingBoxConverter: boundingBoxConverter,
                includeContents: annotation.key != editedCommentKey,
                deletingOtherAppearances: isSyncChange
            )
        }
        // Remove annotations from `Document`
        if !deletedPdfAnnotations.isEmpty {
            for annotation in deletedPdfAnnotations {
                if annotation.flags.contains(.readOnly) {
                    annotation.flags.remove(.readOnly)
                }
            }
            // Replaced annotations (e.g. moved to another page) keep their sidebar rows, so their previews are refreshed. Removed ones disappear.
            let insertedKeys = Set(insertedPdfAnnotations.compactMap({ $0.key }))
            var replacedPdfAnnotations: [PSPDFKit.Annotation] = []
            var removedPdfAnnotations: [PSPDFKit.Annotation] = []
            for annotation in deletedPdfAnnotations {
                if let key = annotation.key, insertedKeys.contains(key) {
                    replacedPdfAnnotations.append(annotation)
                } else {
                    removedPdfAnnotations.append(annotation)
                }
            }
            let parentKey = viewModel.state.key
            let libraryId = viewModel.state.library.identifier
            annotationPreviewController.delete(annotations: replacedPdfAnnotations, parentKey: parentKey, libraryId: libraryId, notify: true)
            annotationPreviewController.delete(annotations: removedPdfAnnotations, parentKey: parentKey, libraryId: libraryId, notify: false)
            viewModel.state.document.remove(annotations: deletedPdfAnnotations, options: nil)
        }
        // Insert new annotations to `Document`
        if !insertedPdfAnnotations.isEmpty {
            // Mark them like database annotations loaded by the provider, so that the search and filter apply to them once they change. Until then they are
            // shown, and changed annotations keep their visibility, as in the sidebar.
            for annotation in insertedPdfAnnotations {
                annotation.source = .database
            }
            viewModel.state.document.add(annotations: insertedPdfAnnotations, options: nil)
            annotationPreviewController.store(
                annotations: insertedPdfAnnotations,
                parentKey: viewModel.state.key,
                libraryId: viewModel.state.library.identifier,
                appearance: viewModel.state.appearance,
                notify: false,
                deletingOtherAppearances: false
            )
        }
        annotationPreviewController.delete(keys: outdatedPreviewKeys, parentKey: viewModel.state.key, libraryId: viewModel.state.library.identifier, notify: true)
        annotationPreviewController.delete(keys: removedPreviewKeys, parentKey: viewModel.state.key, libraryId: viewModel.state.library.identifier, notify: false)
        if !affectedThumbnailPages.isEmpty {
            pdfThumbnailController.delete(pages: affectedThumbnailPages, forKey: viewModel.state.key, libraryId: viewModel.state.library.identifier)
        }
        observeDocument(in: viewModel)

        // Update state
        update(viewModel: viewModel) { state in
            // Update db annotations
            state.databaseAnnotations = objects.freeze()
            if let defaultAnnotationPageLabel {
                state.defaultAnnotationPageLabel = defaultAnnotationPageLabel
            }
            state.texts = texts
            state.comments = comments
            // Annotations changes will be observed by sidebar annotations view controller, if in memory.
            state.changes = .annotations
            state.annotationPages = annotationPages

            state.changedAnnotationKeys = updatedKeys
            state.changedAnnotationPages = affectedThumbnailPages

            // Update selection
            if let key = selectKey {
                _select(key: key, didSelectInDocument: true, state: &state)
            } else if selectionDeleted {
                state.changes.insert(.selectionDeletion)
                _select(key: nil, didSelectInDocument: true, state: &state)
            }
        }

        /// Updates cached text and comment of annotation. Remote changes are always applied. Other changes only when the value changed in the database,
        /// a change made in this reader has its cache updated already.
        func updateTextAndCommentCacheIfNeeded(annotation: PDFDatabaseAnnotation, oldAnnotation: PDFDatabaseAnnotation?, isRemoteChange: Bool) {
            switch annotation.type {
            case .highlight, .underline:
                if isRemoteChange || annotation.text != oldAnnotation?.text {
                    DDLogInfo("PDFReaderActionHandler: update text")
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
                    DDLogInfo("PDFReaderActionHandler: update comment")
                    comments[annotation.key] = htmlAttributedStringConverter.convert(text: annotation.comment, baseAttributes: [.font: viewModel.state.commentFont])
                }

            case .ink, .freeText:
                if isRemoteChange {
                    comments[annotation.key] = nil
                }
            }
        }

        func canUpdate(key: PDFReaderAnnotationKey, item: RItem, at index: Int, viewModel: ViewModel<PDFReaderActionHandler>) -> Bool {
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
            let oldComment = viewModel.state.databaseAnnotations[index].fields.filter(.key(FieldKeys.Item.Annotation.comment)).first?.value
            return oldComment == newComment
        }
    }

    /// Applies properties of database annotation to document annotation, those which differ, and notifies about the changes.
    /// Not used for changes still being written from this document, the document is ahead of the database for those.
    /// - parameter deletingOtherAppearances: `true` for sync changes, so that cached previews in other appearances are deleted. User changes come from
    /// another reader, which already deleted them and rendered its own preview.
    private func update(
        pdfAnnotation: PSPDFKit.Annotation,
        with annotation: PDFDatabaseAnnotation,
        parentKey: String,
        libraryId: LibraryIdentifier,
        appearance: Appearance,
        boundingBoxConverter: AnnotationBoundingBoxConverter,
        includeContents: Bool,
        deletingOtherAppearances: Bool
    ) {
        let changes = Self.reconcileProperties(
            of: pdfAnnotation,
            with: annotation,
            appearance: appearance,
            boundingBoxConverter: boundingBoxConverter,
            includeContents: includeContents
        )

        guard !changes.isEmpty else { return }

        annotationPreviewController.store(
            for: pdfAnnotation,
            parentKey: parentKey,
            libraryId: libraryId,
            appearance: appearance,
            notify: true,
            deletingOtherAppearances: deletingOtherAppearances
        )

        NotificationCenter.default.post(
            name: NSNotification.Name.PSPDFAnnotationChanged,
            object: pdfAnnotation,
            userInfo: [PSPDFAnnotationChangedNotificationKeyPathKey: PdfAnnotationChanges.stringValues(from: changes)]
        )
    }

    /// Applies properties of database annotation to document annotation, those which differ. Values are compared with the same rounding they are
    /// stored with, so that only actual changes (e.g. made in reading mode, in another reader of the same document, or remotely) are applied.
    /// It never writes to the database, records an undo command or posts a notification.
    /// - parameter pdfAnnotation: Document annotation to update.
    /// - parameter annotation: Database annotation with new values.
    /// - parameter appearance: Current appearance, used for color.
    /// - parameter boundingBoxConverter: Bounding box converter.
    /// - parameter includeContents: `false` if contents shouldn't be changed, e.g. because the comment is being edited.
    /// - returns: Applied changes.
    static func reconcileProperties(
        of pdfAnnotation: PSPDFKit.Annotation,
        with annotation: PDFDatabaseAnnotation,
        appearance: Appearance,
        boundingBoxConverter: AnnotationBoundingBoxConverter,
        includeContents: Bool = true
    ) -> PdfAnnotationChanges {
        var changes: PdfAnnotationChanges = []

        // Free text annotations show their comment as the text.
        if includeContents && (pdfAnnotation.contents ?? "") != annotation.comment {
            pdfAnnotation.contents = annotation.comment
            changes.insert(.contents)
        }

        if pdfAnnotation.baseColor != annotation.color {
            let hexColor = annotation.color

            let (color, alpha, blendMode) = AnnotationColorGenerator.color(from: UIColor(hex: hexColor), type: annotation.type, appearance: appearance)
            pdfAnnotation.color = color
            pdfAnnotation.alpha = alpha
            if let blendMode {
                pdfAnnotation.blendMode = blendMode
            }
            pdfAnnotation.baseColor = hexColor

            changes.insert(.color)
        }

        switch annotation.type {
        case .highlight, .underline:
            // Document annotation can be either part of an annotation spanning a page break.
            let newRects = pdfAnnotation.crossPagePart == .next ? annotation.nextPageRects(boundingBoxConverter: boundingBoxConverter) : annotation.rects(boundingBoxConverter: boundingBoxConverter)
            let newBoundingBox = annotation.boundingBox(rects: newRects)
            if newBoundingBox != pdfAnnotation.boundingBox.rounded(to: 3) {
                pdfAnnotation.boundingBox = newBoundingBox
                changes.insert(.boundingBox)
                pdfAnnotation.rects = newRects
                changes.insert(.rects)
            } else {
                let oldRects = (pdfAnnotation.rects ?? []).map({ $0.rounded(to: 3) })
                if newRects != oldRects {
                    pdfAnnotation.rects = newRects
                    changes.insert(.rects)
                }
            }

        case .ink:
            if let inkAnnotation = pdfAnnotation as? PSPDFKit.InkAnnotation {
                let newPaths = annotation.paths(boundingBoxConverter: boundingBoxConverter)
                let oldPaths = (inkAnnotation.lines ?? []).map { points in
                    return points.map({ $0.location.rounded(to: 3) })
                }

                if newPaths != oldPaths {
                    changes.insert(.paths)
                    inkAnnotation.lines = newPaths.map { points in
                        return points.map({ DrawingPoint(cgPoint: $0) })
                    }
                }

                // Line width is stored rounded.
                if let lineWidth = annotation.lineWidth, lineWidth != inkAnnotation.lineWidth.rounded(to: 3) {
                    inkAnnotation.lineWidth = lineWidth
                    changes.insert(.lineWidth)
                }
            }

        case .image:
            let newBoundingBox = annotation.boundingBox(boundingBoxConverter: boundingBoxConverter)
            if pdfAnnotation.boundingBox.rounded(to: 3) != newBoundingBox {
                changes.insert(.boundingBox)
                pdfAnnotation.boundingBox = newBoundingBox
            }

        case .freeText:
            if let textAnnotation = pdfAnnotation as? PSPDFKit.FreeTextAnnotation {
                // Font size is stored rounded.
                if let fontSize = annotation.fontSize, AnnotationsConfig.roundFreeTextAnnotationFontSize(textAnnotation.fontSize) != fontSize {
                    textAnnotation.fontSize = fontSize
                    changes.insert(.fontSize)
                }

                // Bounding box is stored without rotation, so it is compared and applied without rotation as well.
                let newBoundingBox = annotation.boundingBox(boundingBoxConverter: boundingBoxConverter)
                let newRotation = annotation.rotation ?? 0
                let oldBoundingBox = AnnotationConverter.rects(from: textAnnotation)?.first?.rounded(to: 3)
                if oldBoundingBox != newBoundingBox || textAnnotation.rotation != newRotation {
                    if textAnnotation.rotation != newRotation {
                        changes.insert(.rotation)
                    }
                    changes.insert(.boundingBox)
                    textAnnotation.setRotation(0, updateBoundingBox: true)
                    textAnnotation.setBoundingBox(newBoundingBox, transformSize: false)
                    textAnnotation.setRotation(newRotation, updateBoundingBox: true)
                }
            }

        case .note:
            let newBoundingBox = annotation.boundingBox(boundingBoxConverter: boundingBoxConverter)
            if pdfAnnotation.boundingBox.origin.rounded(to: 3) != newBoundingBox.origin {
                changes.insert(.boundingBox)
                pdfAnnotation.boundingBox = newBoundingBox
            }
        }

        return changes
    }

    private func updateTextCache(key: String, text: String, font: UIFont, viewModel: ViewModel<PDFReaderActionHandler>, notifyListeners: Bool) {
        update(viewModel: viewModel, notifyListeners: notifyListeners) { state in
            var (cachedText, attributedTextByFont) = state.texts[key, default: (text, [:])]
            if cachedText != text {
                attributedTextByFont = [:]
            }
            attributedTextByFont[font] = htmlAttributedStringConverter.convert(text: text, baseAttributes: [.font: font])
            state.texts[key] = (text, attributedTextByFont)
        }
    }
}

extension PDFReaderActionHandler: PDFReaderAnnotationProviderDelegate {
    var displayName: String {
        return Defaults.shared.displayName
    }
}
