//
//  ReadingModeHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 25.09.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import RxSwift

/// Drives reading mode in the HTML/EPUB reader, which renders the document's structured text as reflowable HTML over
/// the (hidden) base view inside the same web view.
///
/// Owns the navigation bar toggle button and the structured-document-text extraction which enabling requires. The
/// button reflects the state the reader reports back, not the state which was requested, because the reader can refuse
/// to enable reading mode when the structured text is unavailable.
final class ReadingModeHandler {
    enum Mode {
        /// Reading mode is an overlay which the user turns on and off on top of a document the reader displays itself.
        case overlay
        /// Reading mode is all the reader displays, because it can't display the source document. It's on from the
        /// start, and turning it off closes the reader instead of switching to the document.
        case standalone
    }

    enum State {
        /// Base document is shown.
        case disabled
        /// Structured text is being extracted, or the reader is switching views.
        case loading
        /// Reading mode is shown.
        case enabled
    }

    let mode: Mode
    private let file: FileData
    /// Password of an encrypted source document, needed to extract its text.
    private let password: String?
    private unowned let documentWorkerController: DocumentWorkerController
    private weak var documentController: HtmlEpubDocumentViewController?

    private weak var buttonRef: UIBarButtonItem?
    /// Latest extraction progress reported by the document worker, `nil` while it is unknown.
    private var currentProgress: Double?
    /// Whether the button shows the cycling progress indicator, used while progress is unknown.
    private var showsIndeterminateProgress = false
    /// Worker extracting the structured text of this document, kept so that it can be cleaned up when the reader closes
    /// while the extraction is still running. A one-off worker is finished as soon as its work drains and rejects any
    /// further work, so each extraction gets a fresh one.
    private var worker: DocumentWorkerController.Worker?
    /// Dispose bag of the current extraction, so that starting another one drops the previous subscription.
    private var extractionDisposeBag: DisposeBag?

    private(set) var state: State = .disabled {
        didSet {
            updateButton()
        }
    }
    /// Called when enabling reading mode failed, so that the reader can report it to the user.
    var onEnableFailed: (() -> Void)?
    /// Called in standalone mode when the user turns reading mode off, where there is no document to switch back to.
    var onRequestClose: (() -> Void)?
    /// Called once the reader finished switching between the document and its structured text. The view the user reads
    /// is replaced by the switch, so anything drawn on top of the document has to be drawn again.
    var onDidSwitchView: (() -> Void)?

    init(mode: Mode, file: FileData, password: String?, documentController: HtmlEpubDocumentViewController, documentWorkerController: DocumentWorkerController) {
        self.mode = mode
        self.file = file
        self.password = password
        self.documentController = documentController
        self.documentWorkerController = documentWorkerController
        // In standalone mode the structured text is the whole content of the reader, so it's loaded right away and
        // reading mode is on for as long as the reader is open.
        state = mode == .standalone ? .loading : .disabled
    }

    deinit {
        if let worker {
            documentWorkerController.cleanupWorker(worker)
        }
        DDLogInfo("ReadingModeHandler: deinitialized")
    }

    // MARK: - Actions

    func toggle() {
        guard mode == .overlay else {
            // There is no document to switch back to, the reader of the source document shows it.
            onRequestClose?()
            return
        }

        switch state {
        case .loading:
            // Ignore taps while the previous change is still in flight, the button is disabled anyway.
            break

        case .enabled:
            disable()

        case .disabled:
            enable()
        }
    }

    /// Extracts the structured text and hands it to the reader, which displays it. Standalone mode only, where the
    /// structured text is the whole content of the reader rather than something the user turns on.
    func start() {
        guard mode == .standalone else { return }
        state = .loading
        loadSDTPack { [weak self] didLoad in
            guard let self, !didLoad else { return }
            DDLogError("ReadingModeHandler: could not load structured document text for standalone reading mode")
            reportUnavailable()
        }
    }

    /// Reports the result of the reader creating its content. Standalone mode only - the reader creates it once it has
    /// the structured text, so this is what completes `start()`.
    func documentContentInitialized(didSucceed: Bool) {
        guard mode == .standalone else { return }
        if didSucceed {
            state = .enabled
        } else {
            DDLogError("ReadingModeHandler: reader could not display structured document text")
            reportUnavailable()
        }
    }

    /// There is nothing to show without the structured text. Reporting it closes the reader, so it isn't closed here -
    /// that would take the message away with it before it's read.
    private func reportUnavailable() {
        state = .disabled
        onEnableFailed?()
    }

    private func enable() {
        guard let documentController else { return }
        state = .loading
        // Read aloud may have handed the pack over already, or may be handing it over, in which case reading mode switches
        // once the reader has it. If that handover fails, the pack is extracted again.
        let isHandedOver = documentController.waitForSDTPack { [weak self] didSet in
            guard let self else { return }
            if didSet {
                setReadingModeEnabled(true)
            } else {
                loadAndEnable()
            }
        }
        if !isHandedOver {
            loadAndEnable()
        }

        func loadAndEnable() {
            loadSDTPack { [weak self] didLoad in
                guard let self else { return }
                guard didLoad else {
                    DDLogError("ReadingModeHandler: could not load structured document text")
                    state = .disabled
                    onEnableFailed?()
                    return
                }
                setReadingModeEnabled(true)
            }
        }
    }

    private func disable() {
        state = .loading
        setReadingModeEnabled(false)
    }

    private func setReadingModeEnabled(_ enabled: Bool) {
        guard let documentController else {
            state = .disabled
            return
        }
        documentController.setReadingModeEnabled(enabled) { [weak self] isEnabled in
            guard let self else { return }
            state = isEnabled ? .enabled : .disabled
            if enabled && !isEnabled {
                DDLogError("ReadingModeHandler: reader did not enable reading mode")
                onEnableFailed?()
                return
            }
            onDidSwitchView?()
        }
    }

    // MARK: - Structured document text

    /// Extracts the structured text of the document and hands it to the reader. Reports whether the reader has the pack
    /// afterwards. Progress of the extraction is shown in the toggle button.
    private func loadSDTPack(completion: @escaping (Bool) -> Void) {
        // A one-off worker is finished as soon as its work drains, and rejects anything queued afterwards, so every
        // extraction starts from a fresh worker.
        if let worker {
            documentWorkerController.cleanupWorker(worker)
        }
        let worker = DocumentWorkerController.Worker(file: file, kind: .oneOff, priority: .high, password: password)
        self.worker = worker
        let extractionDisposeBag = DisposeBag()
        self.extractionDisposeBag = extractionDisposeBag

        documentWorkerController.queue(work: .structuredDocumentText, in: worker)
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] update in
                guard let self else { return }

                switch update.kind {
                case .queued:
                    // Extraction is queued but not started yet, progress is unknown.
                    updateProgress(nil)

                case .inProgress(let progress):
                    updateProgress(progress.map({ $0 / 100 }))

                case .failed, .cancelled:
                    DDLogError("ReadingModeHandler: structured document text extraction failed")
                    updateProgress(nil)
                    completion(false)

                case .extractedData(let result, _):
                    // Extraction is done, but handing the pack over and switching the reader to the structured text
                    // still takes a moment, so go back to the indeterminate spinner for the rest of the wait.
                    updateProgress(nil)
                    guard case .structuredDocumentText(let sdtResult) = result else {
                        DDLogError("ReadingModeHandler: unexpected result for structured document text work")
                        completion(false)
                        return
                    }
                    guard let documentController else {
                        completion(false)
                        return
                    }
                    do {
                        let pack = try sdtResult.pack()
                        documentController.setSDTPack(
                            bytes: pack.data,
                            packVersion: pack.header.packVersion,
                            schemaMajorVersion: pack.header.schemaMajorVersion,
                            completion: completion
                        )
                    } catch let error {
                        DDLogError("ReadingModeHandler: could not open structured document text pack - \(error)")
                        completion(false)
                    }
                }
            })
            .disposed(by: extractionDisposeBag)
    }

    // MARK: - Button

    func createReadingModeButton() -> UIBarButtonItem {
        let item = ReadingModeBarButton.create { [weak self] in
            self?.toggle()
        }
        buttonRef = item
        // Standalone mode starts loading before the button exists, so the button is brought up to the current state.
        updateButton()
        return item
    }

    private func updateButton() {
        guard let item = buttonRef else { return }
        let isLoading = state == .loading
        ReadingModeBarButton.update(item, isSelected: state == .enabled)
        item.isEnabled = !isLoading
        if isLoading {
            updateProgress(currentProgress)
        } else {
            currentProgress = nil
            hideProgress(in: item)
        }

        func hideProgress(in item: UIBarButtonItem) {
            if showsIndeterminateProgress {
                item.removeAllSymbolEffects()
                showsIndeterminateProgress = false
            }
            item.image = ReadingModeBarButton.image
        }
    }

    /// Reflects the extraction progress in the button while loading. No-op otherwise.
    private func updateProgress(_ progress: Double?) {
        currentProgress = progress
        guard state == .loading, let item = buttonRef else { return }
        showProgress(progress, in: item)

        /// The progress indicator takes the place of the icon while loading. Its spokes light up as progress is reported, and cycle while
        /// progress is unknown. The symbol needs iOS 18, so on earlier versions the disabled icon stays.
        func showProgress(_ progress: Double?, in item: UIBarButtonItem) {
            guard #available(iOS 18.0, *) else { return }
            if let progress {
                if showsIndeterminateProgress {
                    item.removeAllSymbolEffects()
                    showsIndeterminateProgress = false
                }
                item.image = UIImage(systemName: ReadingModeBarButton.progressImageSystemName, variableValue: progress)
            } else if !showsIndeterminateProgress {
                item.image = UIImage(systemName: ReadingModeBarButton.progressImageSystemName)
                item.addSymbolEffect(.variableColor.iterative, options: .repeat(.continuous))
                showsIndeterminateProgress = true
            }
        }
    }
}

/// Reading mode toggle in the navigation bar, shared by the readers which offer reading mode. It's selected while reading mode is shown. It's a
/// plain item, rather than a custom view, so that it can be presented in a vertical navigation bar (e.g. iPhone Duo).
enum ReadingModeBarButton {
    static var image: UIImage { Asset.Images.pdfRawReader.image }
    /// Symbol shown in place of the image while reading mode loads. Its spokes light up with the variable value.
    static let progressImageSystemName = "progress.indicator"

    /// - parameter isEnabled: Whether the button can be tapped.
    /// - parameter action: Called when the button is tapped.
    static func create(isEnabled: Bool = true, action: @escaping () -> Void) -> UIBarButtonItem {
        // The title isn't shown with the image, but is used by the overflow menu and the large content viewer.
        let primaryAction = UIAction(title: L10n.AccessibilityPopup.showReader, image: image) { _ in
            action()
        }
        let item = UIBarButtonItem(primaryAction: primaryAction)
        item.accessibilityLabel = L10n.Accessibility.Speech.showReader
        item.isEnabled = isEnabled
        return item
    }

    static func update(_ item: UIBarButtonItem, isSelected: Bool) {
        item.isSelected = isSelected
        item.tintColor = isSelected ? Asset.Colors.zoteroBlue.color : nil
    }
}
