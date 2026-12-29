//
//  SpeechManager.swift
//  Zotero
//
//  Created by Michal Rentka on 11.03.2025.
//  Copyright © 2025 Corporation for Digital Scholarship. All rights reserved.
//

import AVFoundation
import NaturalLanguage
import UIKit

import Alamofire
import CocoaLumberjackSwift
import RxCocoa
import RxSwift

/// Position of a read-aloud text unit, in the form the reader's render layer needs: the PDF reader draws
/// structured-document-text geometry, while the HTML/EPUB reader maps reader SDT positions to the DOM.
enum ReadAloudPosition {
    /// Bounding rects (PDF coordinate space) of the unit. Empty when the unit has no geometry.
    case pdf(rects: [CGRect])
    /// Reader SDT positions of the unit's first (`start` path) and last (`end` path) character.
    case htmlEpub(sdtStart: [Int], sdtEnd: [Int])
}

protocol SpeechManagerDelegate: AnyObject {
    associatedtype Index: Hashable

    var documentTitle: String? { get }
    /// Authors of the document, shown with the title in Now Playing.
    var documentAuthors: String? { get }
    /// File of the document being read. Used by `SpeechManager` to extract structured document text for the whole document.
    var documentFile: FileData? { get }
    /// File derived data (structured document text) is stored next to. Differs from `documentFile` when the reader works on a
    /// temporary copy of the attachment (HTML/EPUB), so that the cached data outlives the copy. Defaults to `documentFile`.
    var documentSidecarFile: FileData? { get }
    /// Password for the document, if it is locked/encrypted.
    var documentPassword: String? { get }
    func getCurrentPageIndex() -> Index
    func getNextPageIndex(from currentPageIndex: Index) -> Index?
    func getPreviousPageIndex(from currentPageIndex: Index) -> Index?
    /// Maps a 0-based structured-document-text page index to the delegate's page index type. Returns nil if the page
    /// is out of bounds.
    func pageIndex(forStructuredDocumentTextPage page: Int) -> Index?
    func moved(to pageIndex: Index, from previousPageIndex: Index)
    func focusPage(_ pageIndex: Index)
    /// Whether read-aloud paragraphs are built from SDT segments carrying reader SDT positions (`SDTReadAloudSegments`,
    /// HTML/EPUB), which are needed to create annotations, instead of `SpeechDocumentParser` with page geometry (PDF).
    /// Their positions are mapped to and from reader source positions by `SDTPositionMapper`. False by default.
    var readAloudUsesSDTSegments: Bool { get }
    /// Hands the structured-document-text pack to the reader, if it needs it (HTML/EPUB, to spotlight the text being read
    /// and to create annotations). Does nothing by default.
    func readAloudLoaded(sdtPackData: Data, packVersion: Int, schemaMajorVersion: Int)
    /// The structured-document-text block index currently in view, so playback starts where the reader is. Read fresh at
    /// each play (not cached), reflecting the current scroll position. Nil (the default) means "start at the beginning".
    func readAloudVisibleStartBlockIndex(completion: @escaping (Int?) -> Void)
    /// The 0-based structured-document-text page index for one of the delegate's page indices — the inverse of
    /// `pageIndex(forStructuredDocumentTextPage:)`. Used to store a resume position, whose page index is in
    /// structured-document-text space. Returns nil if the page has no structured-document-text counterpart.
    func structuredDocumentTextPage(forPageIndex pageIndex: Index) -> Int?
    /// Called when the highlighted text changes during text-to-speech playback.
    /// The highlight covers the current text unit (sentence or paragraph) being spoken, matching the voice's
    /// segmentation granularity. Local voices and remote voices with sentence granularity highlight sentences;
    /// remote voices with paragraph granularity highlight paragraphs.
    ///
    /// - Parameters:
    ///   - position: Position of the unit, in the form matching the reader's render layer.
    ///   - pageIndex: The page index where the text is located.
    func readAloudHighlightChanged(position: ReadAloudPosition, pageIndex: Index)
    /// Called when the annotation preview highlight changes during a highlight session (session start, move, extend,
    /// tool/color change); see `readAloudHighlightChanged` for `position`. Nothing is persisted here — this is a
    /// transient preview only.
    func annotationPreviewChanged(position: ReadAloudPosition, pageIndex: Index, tool: AnnotationTool, color: String)
    /// Called only when the user confirms an annotation from the highlighter overlay (never during move/extend/cancel).
    /// This is the single point at which the annotation is written to the database and synced.
    func createAnnotation(ofType tool: AnnotationTool, color: String, position: ReadAloudPosition, onPage pageIndex: Index)
    /// Called when the highlight session ends (both confirmed and discarded), to remove the annotation preview highlight.
    /// In the confirmed case it's called right after `createAnnotation`.
    func clearAnnotationPreview()
}

extension SpeechManagerDelegate {
    /// Default: Now Playing shows only the title.
    var documentAuthors: String? {
        return nil
    }

    /// Default: the document file itself (PDF opens the attachment directly).
    var documentSidecarFile: FileData? {
        return documentFile
    }

    /// Default: use the built-in structured-document-text parser (PDF).
    var readAloudUsesSDTSegments: Bool {
        return false
    }

    /// Default: the reader doesn't need the pack (PDF).
    func readAloudLoaded(sdtPackData: Data, packVersion: Int, schemaMajorVersion: Int) {}

    /// Default: no in-view block (PDF picks its start page from `getCurrentPageIndex`).
    func readAloudVisibleStartBlockIndex(completion: @escaping (Int?) -> Void) {
        completion(nil)
    }
}

/// A reader structured-document-text position: `start`/`end` child-index paths into the content tree, each ending in a
/// character offset. The same shape the reader uses for read-aloud segments and annotation creation.
struct SDTPosition {
    let start: [Int]
    let end: [Int]
}

/// An HTML/EPUB read-aloud segment built from structured document text (`SDTReadAloudSegments`), in the shape the reader
/// uses: the spoken `text`, its reader SDT position (`start`/`end` child-index paths into the content tree), and whether it
/// begins a new paragraph. Used to build the read-aloud paragraph model and to create annotations from a selected text range.
struct SDTSpeechSegment {
    let text: String
    let start: [Int]
    let end: [Int]
    let isParagraphStart: Bool
}

enum SpeechState: Equatable {
    enum OutOfCreditsReason {
        case dailyLimitExceeded
        case quotaExceeded
    }

    /// First-time initialization (fetching text, detecting voice). All controls disabled.
    case initializing
    /// Loading a new segment after navigation (forward/backward). Navigation controls remain enabled.
    case loading
    case speaking, paused, stopped
    case outOfCredits(OutOfCreditsReason)

    var isStopped: Bool {
        switch self {
        case .speaking, .initializing, .loading, .paused, .outOfCredits:
            return false

        case .stopped:
            return true
        }
    }

    var isPaused: Bool {
        switch self {
        case .speaking, .initializing, .loading, .stopped, .outOfCredits:
            return false

        case .paused:
            return true
        }
    }

    var isSpeaking: Bool {
        switch self {
        case .stopped, .initializing, .loading, .paused, .outOfCredits:
            return false

        case .speaking:
            return true
        }
    }

    var isSpeakingOrLoading: Bool {
        switch self {
        case .stopped, .paused, .outOfCredits:
            return false

        case .speaking, .initializing, .loading:
            return true
        }
    }

    /// Whether no reading session is in progress — a session that ran out of credits has ended just like a stopped one.
    var isStoppedOrOutOfCredits: Bool {
        switch self {
        case .speaking, .initializing, .loading, .paused:
            return false

        case .stopped, .outOfCredits:
            return true
        }
    }

    var isOutOfCredits: Bool {
        switch self {
        case .speaking, .initializing, .loading, .paused, .stopped:
            return false

        case .outOfCredits:
            return true
        }
    }
}

/// Read aloud session which can own playback, see `SpeechPlaybackOwnership`.
protocol SpeechPlaybackOwner: AnyObject {
    /// Called when another session starts playback. The owner has to stop and release Now Playing right away.
    func playbackTakenOver()
}

/// Makes sure that only one read aloud session plays at a time. Sessions are started from readers (there can be more of them
/// in multiple windows) and from CarPlay, and all of them share the audio session, remote commands and Now Playing info,
/// which are app-wide. Starting a session stops the previous one. Used on the main queue only.
final class SpeechPlaybackOwnership {
    private weak var owner: SpeechPlaybackOwner?

    func claim(by newOwner: SpeechPlaybackOwner) {
        guard owner !== newOwner else { return }
        // Kept strongly while it stops, since whoever holds the previous session can release it in the meantime.
        let previousOwner = owner
        owner = newOwner
        previousOwner?.playbackTakenOver()
    }
}

enum SpeechVoice: Equatable {
    case local(AVSpeechSynthesisVoice)
    case remote(RemoteVoice)
}

final class SpeechManager<Delegate: SpeechManagerDelegate>: NSObject, VoiceProcessorDelegate, @unchecked Sendable {
    private enum Error: Swift.Error {
        case cantGetText
    }

    /// A readable paragraph, resolved to the delegate's page index type.
    struct SpeechParagraph {
        let text: String
        let page: Delegate.Index
        /// Character offset of the paragraph within its page's readable text.
        let pageOffset: Int
        /// Bounding rects (PDF space) on its page..
        let rects: [CGRect]
        /// Per-character glyph rect (PDF space) aligned 1:1 with `text`; see `SpeechDocumentParser.Paragraph.charRects`.
        let charRects: [CGRect?]
        /// Reader SDT positions for slices of `text` (HTML/EPUB only; empty for PDF). See `SpeechDocumentParser.SDTSpan`.
        let sdtSpans: [SpeechDocumentParser.SDTSpan]

        init(text: String, page: Delegate.Index, pageOffset: Int, rects: [CGRect], charRects: [CGRect?], sdtSpans: [SpeechDocumentParser.SDTSpan] = []) {
            self.text = text
            self.page = page
            self.pageOffset = pageOffset
            self.rects = rects
            self.charRects = charRects
            self.sdtSpans = sdtSpans
        }
    }

    /// Current speech position, anchored to a paragraph.
    private struct Position {
        var paragraphIndex: Int
        /// Range of the currently spoken segment within the paragraph (word-level for local, sentence/paragraph for remote).
        var range: NSRange
        /// Range of the highlighted unit (sentence or paragraph) within the paragraph.
        var highlightRange: NSRange
        var highlightGranularity: NLTokenUnit
    }

    private enum NavigationDirection {
        case forward
        case backward
    }

    /// Where playback should begin.
    enum StartTarget {
        /// The first readable paragraph at or after the delegate's current page.
        case currentPage
        /// Start at a page-text offset resolved by the closure from the text of `page` (used for a PSPDFKit text
        /// selection), then map to a paragraph. The selection carries its own page, because it can be made on any
        /// visible page, not just the delegate's current one (two pages are visible in double-page mode).
        case pageTextOffset(page: Delegate.Index, map: (String) -> Int)
        /// Start at the beginning of the sentence lying closest to `point` (PDF coordinate space) on `page`. Used by the
        /// PDF reader's long-press menu, where the press lands on empty space rather than on a text selection.
        case closestSentence(point: CGPoint, page: Delegate.Index)
        /// Start at the reader's text selection, given as the source position the reader reported for it. Mapped to an
        /// SDT position (`SDTPositionMapper`) once the document has loaded, because the mapper is created from its
        /// structured document text. Used by the HTML/EPUB reader's selection menu; falls back to starting where the reader
        /// is when the position can't be mapped or covers no read-aloud segment.
        case readerSelection(ReaderSourcePosition)
        /// Resume at a previously reported sentence anchor (see `ReadAloudResumePosition`), looking that sentence up
        /// again in the current document. Falls back to starting where the reader is when it can't be found.
        case resume(ReadAloudResumePosition)
        /// The first readable paragraph of the document, regardless of where the reader is.
        case documentStart
    }

    /// Time window within which a second forward/backward call upgrades the pending sentence skip to a paragraph skip.
    private let navigationMultiTapInterval: TimeInterval = 0.3
    /// Time without another forward/backward navigation after which the new position is spoken.
    private static var navigationDebounceInterval: TimeInterval { 0.5 }
    /// Shorter debounce for navigation which was already delayed by `navigationMultiTapInterval`.
    private let multiTapNavigationDebounceInterval: TimeInterval = 0.25
    private let parsingQueue: DispatchQueue
    let state: BehaviorRelay<SpeechState>
    let remainingTime: BehaviorRelay<TimeInterval?>
    /// Progress (0...1) of structured document text extraction while the document is being loaded, or `nil` when the
    /// progress is not yet known (indeterminate). Reset to `nil` once extraction finishes.
    let extractionProgress: BehaviorRelay<Double?>
    private let disposeBag: DisposeBag
    /// Work of the current playback session which outlives a state change: document extraction and parsing, voice
    /// downgrade. Replaced when playback is taken over, see `stopCompletely()`.
    private var playbackDisposeBag: DisposeBag
    /// Incremented when document loading is cancelled, so that a parse which already finished (it can't be cancelled) or a
    /// reader segments callback doesn't continue a session which was stopped.
    private var documentLoadingGeneration: Int
    private unowned let speechPlaybackOwnership: SpeechPlaybackOwnership
    private unowned let remoteVoicesController: RemoteVoicesController
    private unowned let documentWorkerController: DocumentWorkerController
    private unowned let documentPreviewController: DocumentPreviewController
    private let nowPlayingManager: NowPlayingManager
    /// Cover image of the document, shown as Now Playing artwork. Loaded once, then reused across playback restarts.
    private var coverImage: UIImage?
    /// Loading (or generation) of the cover image.
    private var coverDisposable: Disposable?

    private var processor: VoiceProcessor!
    private var position: Position? {
        didSet {
            reportSpeakingPosition()
        }
    }
    /// Sentence last handed to `onSpeakingPositionChanged`, so that word-level progress within one sentence doesn't
    /// report it again (and, for HTML/EPUB, doesn't ask the reader to map it again).
    private var lastReportedSentence: (paragraphIndex: Int, range: NSRange)?
    /// The page currently handed to the voice processor. Used to map processor-reported page-text offsets back to a paragraph.
    private var currentSpeakingPage: Delegate.Index?
    /// `true` while a session started paused (see `start(_:paused:)`) hasn't played yet. The processor has nothing to resume then, so resuming starts
    /// speaking at the current position.
    private var isPausedBeforePlayback = false
    /// `true` while a session is being started paused, so that it ends up paused at the resolved position instead of speaking.
    private var shouldStartPaused = false
    /// Readable paragraphs for the whole document, in reading order.
    private var paragraphs: [SpeechParagraph]
    /// Indices into `paragraphs`, grouped by page in reading order.
    private var paragraphIndicesByPage: [Delegate.Index: [Int]]
    /// Whether the whole document has already been extracted and cached.
    private var documentLoaded: Bool
    /// Maps SDT positions of HTML/EPUB to and from reader source positions (the format resume positions are stored and synced
    /// in). Created with the paragraphs when the document is loaded.
    private var positionMapper: SDTPositionMapper?
    /// Document language (BCP-47 tag) read from the structured document text metadata, if any.
    private var documentLanguage: String?
    /// Worker used to extract structured document text for the whole document.
    private var speechWorker: DocumentWorkerController.Worker?
    /// Navigation tap waiting for the multi-tap window to elapse. Executed as a sentence skip if no second tap
    /// arrives within `navigationMultiTapInterval`; replaced by a paragraph skip if one does.
    private var pendingNavigation: (direction: NavigationDirection, workItem: DispatchWorkItem)?
    let highlightSessionManager: SpeechHighlightSessionManager<SpeechManager<Delegate>>
    var onHighlightSessionTimedOut: (() -> Void)?
    var onSpeakingPositionChanged: ((ReadAloudResumePosition) -> Void)?
    /// Called when playback is stopped because another session started, before the session stops.
    var onPlaybackTakenOver: (() -> Void)?
    private weak var delegate: Delegate?
    var voice: SpeechVoice? { processor.speechVoice }
    var language: String? { processor.preferredLanguage }
    var speechRateModifier: Float { processor.speechRateModifier }
    var detectedLanguage: String {
        return processor.detectedLanguage ?? "en"
    }
    /// Current position expressed as a page-text offset range, for the voice processors (which work in page-text offsets).
    fileprivate var speechRange: NSRange? {
        guard let position, position.paragraphIndex < paragraphs.count else { return nil }
        let paragraph = paragraphs[position.paragraphIndex]
        return NSRange(location: paragraph.pageOffset + position.range.location, length: position.range.length)
    }
    var currentPageIndex: Delegate.Index? { delegate?.getCurrentPageIndex() }
    /// Granularity at which the read-aloud highlight is rendered. Mirrors the voice's segmentation granularity:
    /// remote voices use their declared granularity, local voices always highlight sentences (since they emit
    /// word-level progress events).
    private var highlightGranularity: NLTokenUnit {
        switch processor.speechVoice {
        case .remote(let voice):
            return voice.granularity == .paragraph ? .paragraph : .sentence

        case .local, .none:
            return .sentence
        }
    }

    private func findHighlightUnit(at index: Int, in text: String, granularity: NLTokenUnit) -> (text: String, range: NSRange)? {
        switch granularity {
        case .paragraph:
            return TextTokenizer.findParagraphContaining(index: index, in: text)

        case .sentence:
            return TextTokenizer.findSentenceContaining(index: index, in: text)

        case .word, .document:
            return nil

        @unknown default:
            return nil
        }
    }

    /// Returns the current read-aloud highlight rects (PDF space) and page index, if speech is active.
    /// The highlight covers a sentence or paragraph depending on the voice's segmentation granularity.
    var currentReadAloudHighlight: (rects: [CGRect], pageIndex: Delegate.Index)? {
        guard let position, position.paragraphIndex < paragraphs.count else { return nil }
        let paragraph = paragraphs[position.paragraphIndex]
        let range = position.highlightRange
        guard range.length > 0 else { return nil }
        let rects = highlightRects(paragraph: paragraph, highlightRange: range)
        guard !rects.isEmpty else { return nil }
        return (rects, paragraph.page)

        /// Merged PDF-space highlight rects for `highlightRange` (character offsets within `paragraph.text`), derived
        /// from the paragraph's precomputed per-character geometry.
        func highlightRects(paragraph: SpeechParagraph, highlightRange: NSRange) -> [CGRect] {
            let pageTextRange = NSRange(location: paragraph.pageOffset + highlightRange.location, length: highlightRange.length)
            return SpeechDocumentParser.pdfLineRects(forRange: pageTextRange, in: segments(forPage: paragraph.page))
        }
    }

    // MARK: - Paragraph model helpers

    /// Page-local segments (text + page offset + per-character rects) for the given page, in reading order. Handed to
    /// voice processors and used to derive highlight rects.
    private func segments(forPage page: Delegate.Index) -> [SpeechDocumentParser.Segment] {
        return (paragraphIndicesByPage[page] ?? []).map {
            SpeechDocumentParser.Segment(text: paragraphs[$0].text, pageOffset: paragraphs[$0].pageOffset, charRects: paragraphs[$0].charRects, sdtSpans: paragraphs[$0].sdtSpans)
        }
    }

    /// Position of `highlightRange` (character offsets within `paragraph.text`) for the delegate: reader SDT positions
    /// when the paragraph model was built from SDT segments (HTML/EPUB), PDF geometry otherwise.
    private func highlightPosition(paragraph: SpeechParagraph, highlightRange: NSRange) -> ReadAloudPosition {
        let pageTextRange = NSRange(location: paragraph.pageOffset + highlightRange.location, length: highlightRange.length)
        let segments = segments(forPage: paragraph.page)
        if let sdt = SpeechDocumentParser.sdtPositionRange(forRange: pageTextRange, in: segments) {
            return .htmlEpub(sdtStart: sdt.start, sdtEnd: sdt.end)
        }
        return .pdf(rects: SpeechDocumentParser.pdfLineRects(forRange: pageTextRange, in: segments))
    }

    /// Reports the sentence being read as a resume anchor — the representation that is stored and synced. PDF resolves
    /// it from the sentence's geometry; HTML/EPUB asks the reader to map the sentence back to its own source position,
    /// so that one arrives asynchronously.
    private func reportSpeakingPosition() {
        guard let onSpeakingPositionChanged, let position, position.paragraphIndex < paragraphs.count else { return }
        let paragraph = paragraphs[position.paragraphIndex]
        guard let sentence = findHighlightUnit(at: position.range.location, in: paragraph.text, granularity: .sentence) else { return }
        if let lastReportedSentence, lastReportedSentence.paragraphIndex == position.paragraphIndex, lastReportedSentence.range == sentence.range {
            return
        }
        lastReportedSentence = (position.paragraphIndex, sentence.range)

        switch highlightPosition(paragraph: paragraph, highlightRange: sentence.range) {
        case .pdf(let rects):
            guard !rects.isEmpty, let pageIndex = delegate?.structuredDocumentTextPage(forPageIndex: paragraph.page) else { return }
            onSpeakingPositionChanged(.pdf(pageIndex: pageIndex, rects: rects))

        case .htmlEpub(let sdtStart, let sdtEnd):
            guard let source = positionMapper?.sourcePosition(for: SDTPosition(start: sdtStart, end: sdtEnd)) else { return }
            // Reading mode of a PDF maps the sentence to its geometry in the PDF, which is reported as the PDF reader reports its own
            // position, so that the PDF reader can continue from it and it's stored the same way.
            onSpeakingPositionChanged(ReadAloudResumePosition(json: source) ?? .reader(source: source))
        }
    }

    /// Maps a page-text offset on `page` to a paragraph index and the offset within that paragraph.
    private func resolveParagraph(atPageTextOffset offset: Int, page: Delegate.Index) -> (index: Int, offset: Int)? {
        let indices = paragraphIndicesByPage[page] ?? []
        guard let first = indices.first else { return nil }
        var chosen = first
        for index in indices {
            if paragraphs[index].pageOffset <= offset {
                chosen = index
            } else {
                break
            }
        }
        let paragraph = paragraphs[chosen]
        return (chosen, max(0, min(offset - paragraph.pageOffset, paragraph.text.count)))
    }

    init(
        delegate: Delegate,
        voiceLanguage: String?,
        remoteVoiceTier: RemoteVoice.Tier?,
        speechPlaybackOwnership: SpeechPlaybackOwnership,
        remoteVoicesController: RemoteVoicesController,
        documentWorkerController: DocumentWorkerController,
        documentPreviewController: DocumentPreviewController
    ) {
        self.delegate = delegate
        self.speechPlaybackOwnership = speechPlaybackOwnership
        self.remoteVoicesController = remoteVoicesController
        self.documentWorkerController = documentWorkerController
        self.documentPreviewController = documentPreviewController
        paragraphs = []
        paragraphIndicesByPage = [:]
        documentLoaded = false
        highlightSessionManager = SpeechHighlightSessionManager<SpeechManager<Delegate>>()
        state = BehaviorRelay(value: .stopped)
        remainingTime = BehaviorRelay(value: nil)
        extractionProgress = BehaviorRelay(value: nil)
        disposeBag = DisposeBag()
        playbackDisposeBag = DisposeBag()
        documentLoadingGeneration = 0
        nowPlayingManager = NowPlayingManager()
        parsingQueue = DispatchQueue(label: "SpeechManager.ParsingQueue", qos: .userInteractive, attributes: .concurrent)
        super.init()
        highlightSessionManager.delegate = self
        highlightSessionManager.onSessionTimedOut = { [weak self] in
            self?.onHighlightSessionTimedOut?()
        }
        // Speech rate is remembered across documents, so that reading always starts with the previously used rate.
        let storedSpeechRate = Defaults.shared.speechRate
        if let remoteVoiceTier {
            processor = RemoteVoiceProcessor(
                language: voiceLanguage,
                detectedLanguage: nil,
                tier: remoteVoiceTier,
                speechRateModifier: storedSpeechRate,
                delegate: self,
                remoteVoicesController: remoteVoicesController
            )
        } else {
            processor = LocalVoiceProcessor(language: voiceLanguage, detectedLanguage: nil, speechRateModifier: storedSpeechRate, delegate: self)
        }

        setupNowPlayingManager()

        state
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] state in
                guard let self else { return }
                switch state {
                case .speaking, .initializing, .loading:
                    // Loading of the next segment (or a restart) is part of playing, so that Now Playing doesn't flip to paused
                    // between sentences. Before the first start Now Playing isn't active yet, so this is ignored.
                    nowPlayingManager.updatePlaybackState(isPlaying: true)

                case .paused:
                    nowPlayingManager.updatePlaybackState(isPlaying: false)

                case .outOfCredits:
                    nowPlayingManager.updatePlaybackState(isPlaying: false)

                case .stopped:
                    // The extracted paragraphs are kept across stops so playback can restart without re-loading them.
                    position = nil
                    lastReportedSentence = nil
                    currentSpeakingPage = nil
                    processor.detectedLanguage = nil
                    pendingNavigation?.workItem.cancel()
                    pendingNavigation = nil
                    nowPlayingManager.deactivate()
                }
            })
            .disposed(by: disposeBag)

        func setupNowPlayingManager() {
            // Play and pause are handled separately from toggle, so that a command which couldn't be performed doesn't invert
            // the following ones. Loading of the next segment is part of playing, so it can be paused. While the document is
            // being loaded playback can't be paused, so the command fails and the system keeps its button.
            nowPlayingManager.playbackCommandHandler = { [weak self] command in
                guard let self else { return false }
                let currentState = state.value
                switch command {
                case .play:
                    switch currentState {
                    case .paused, .outOfCredits:
                        resume()
                        return true

                    case .speaking, .loading:
                        return true

                    case .initializing, .stopped:
                        return false
                    }

                case .pause:
                    switch currentState {
                    case .speaking, .loading:
                        pause()
                        return true

                    case .paused, .outOfCredits:
                        return true

                    case .initializing, .stopped:
                        return false
                    }

                case .togglePlayPause:
                    switch currentState {
                    case .paused, .outOfCredits:
                        resume()
                        return true

                    case .speaking, .loading:
                        pause()
                        return true

                    case .initializing, .stopped:
                        return false
                    }
                }
            }
            nowPlayingManager.forwardHandler = { [weak self] in
                self?.navigateForward()
            }
            nowPlayingManager.backwardHandler = { [weak self] in
                self?.navigateBackward()
            }
        }
    }

    deinit {
        coverDisposable?.dispose()
        if let speechWorker {
            documentWorkerController.cleanupWorker(speechWorker)
        }
        DDLogInfo("SpeechManager deinitialized")
    }

    // MARK: - Actions

    /// Starts a session at given target.
    /// - parameter target: Where reading starts.
    /// - parameter paused: If `true`, the session is prepared at the target, with its sentence highlighted, but stays paused until `resume()` is called.
    func start(_ target: StartTarget, paused: Bool = false) {
        isPausedBeforePlayback = false
        shouldStartPaused = paused
        // Stop whatever else is reading right away, so that two sessions don't read over each other while this document loads.
        speechPlaybackOwnership.claim(by: self)
        state.accept(.initializing)
        // Ask the processor whether playback may start at all (remote voices need credits) before extracting the
        // document, so that an out-of-credits session fails right away instead of after the whole document has been
        // extracted and parsed. Local voices report back immediately.
        processor.verifyPlaybackAllowed { [weak self] outOfCreditsReason in
            guard let self, state.value == .initializing else { return }
            if let outOfCreditsReason {
                DDLogInfo("SpeechManager: can't start playback, out of credits")
                state.accept(.outOfCredits(outOfCreditsReason))
                return
            }
            guard let delegate else {
                DDLogError("SpeechManager: can't get delegate")
                state.accept(.stopped)
                return
            }

            // Load (extract and cache) the whole document once, then detect the session language and start playback.
            // No further document data is requested afterwards.
            loadDocumentIfNeeded(manager: self) { [weak self] success in
                guard let self, state.value == .initializing else { return }
                guard success else {
                    state.accept(.stopped)
                    return
                }
                // Playback is possible, so the audio session can be taken over from whatever else is playing.
                // The cover (once a reused session loaded it) is shown right away, otherwise Now Playing is updated once it's loaded or generated.
                nowPlayingManager.activate(title: delegate.documentTitle, artist: delegate.documentAuthors, artwork: coverImage)
                generateCoverIfNeeded(manager: self, file: delegate.documentFile)
                // Set the session language from the document metadata before playback starts, so that the voice stays
                // constant for the whole session. No-op when the user has already picked a language or it was already set.
                applySessionLanguageIfNeeded(manager: self)
                startPlayback(target: target, manager: self)
            }
        }

        // Everything below runs from inside the callbacks above (or from a callback of its own), so each function takes
        // the manager rather than capturing it — a callback then holds only its own weak reference.

        /// Loads the stored document cover, or generates and stores it, then shows it in Now Playing. Done on the preview queue,
        /// since finding the stored cover needs the MD5 of the document, which may not be cached yet.
        func generateCoverIfNeeded(manager: SpeechManager<Delegate>, file: FileData?) {
            guard manager.coverImage == nil, manager.coverDisposable == nil, let file, DocumentPreviewController.supports(contentType: file.mimeType) else { return }
            manager.coverDisposable = manager.documentPreviewController
                .preview(for: file.createUrl(), contentType: file.mimeType)
                .observe(on: MainScheduler.instance)
                // `coverDisposable` is kept after completion, so that a document without a suitable cover (or a failed
                // generation, logged by `DocumentPreviewController`) isn't retried on each playback start.
                .subscribe(onSuccess: { [weak manager] previewURL in
                    guard let manager, let previewURL, let image = UIImage(contentsOfFile: previewURL.path) else { return }
                    manager.coverImage = image
                    // Shown right away if Now Playing is active, otherwise with its next activation.
                    manager.nowPlayingManager.update(artwork: image)
                })
        }

        /// Sets the session language from the document metadata (defaulting to English when absent), so that the voice
        /// stays constant for the whole session. No-op when the user has chosen a language explicitly or it was already
        /// set.
        func applySessionLanguageIfNeeded(manager: SpeechManager<Delegate>) {
            guard manager.processor.preferredLanguage == nil, manager.processor.detectedLanguage == nil else { return }
            let language = manager.documentLanguage ?? "en"
            manager.processor.detectedLanguage = language
            DDLogInfo("SpeechManager: using session language \(language) (from document metadata: \(manager.documentLanguage != nil))")
        }

        /// Extracts and caches structured document text for the whole document, keeping only readable (paragraph/list)
        /// content. Calls `completion(true)` once the cache is ready (or already present), `completion(false)` on failure.
        func loadDocumentIfNeeded(manager: SpeechManager<Delegate>, completion: @escaping (Bool) -> Void) {
            if manager.documentLoaded {
                completion(true)
                return
            }
            guard let delegate = manager.delegate, let file = delegate.documentFile else {
                DDLogError("SpeechManager: can't get document file")
                completion(false)
                return
            }
            let sidecarFile = delegate.documentSidecarFile ?? file
            let worker = manager.speechWorker ?? DocumentWorkerController.Worker(file: file, sidecarFile: sidecarFile, kind: .oneOff, priority: .high, password: delegate.documentPassword)
            manager.speechWorker = worker
            let generation = manager.documentLoadingGeneration
            let start = CFAbsoluteTimeGetCurrent()
            manager.documentWorkerController.queue(work: .structuredDocumentText, in: worker)
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak manager] update in
                    guard let manager else { return }
                    switch update.kind {
                    case .failed, .cancelled:
                        DDLogError("SpeechManager: structured document text extraction failed")
                        manager.extractionProgress.accept(nil)
                        // Drop the finished one-off worker so a retry creates a fresh one.
                        manager.speechWorker = nil
                        completion(false)

                    case .queued:
                        // Extraction is queued but not started yet; progress is unknown (indeterminate).
                        manager.extractionProgress.accept(nil)

                    case .inProgress(let progress):
                        manager.extractionProgress.accept(progress.map { $0 / 100 })

                    case .extractedData(let result, _):
                        manager.extractionProgress.accept(nil)
                        switch result {
                        case .structuredDocumentText(let result):
                            let pack: SDTPack
                            do {
                                pack = try result.pack()
                            } catch {
                                DDLogError("SpeechManager: could not open structured document text pack - \(error)")
                                manager.speechWorker = nil
                                completion(false)
                                return
                            }
                            // Deref the delegate weakly (don't capture it in this long-lived subscription — that would
                            // retain the reader).
                            guard let delegate = manager.delegate else {
                                completion(false)
                                return
                            }
                            delegate.readAloudLoaded(sdtPackData: pack.data, packVersion: pack.header.packVersion, schemaMajorVersion: pack.header.schemaMajorVersion)
                            let usesSDTSegments = delegate.readAloudUsesSDTSegments
                            // Building the paragraphs of the whole document can be heavy, so do it off the main thread.
                            manager.parsingQueue.async { [weak manager] in
                                let materialized: [String: Any]
                                do {
                                    materialized = try pack.materialize()
                                } catch {
                                    DDLogError("SpeechManager: could not materialize structured document text - \(error)")
                                    materialized = [:]
                                }
                                if usesSDTSegments {
                                    // HTML/EPUB segments carry the SDT positions needed to create annotations.
                                    let segments = SDTReadAloudSegments.segments(from: materialized)
                                    let language = SpeechDocumentParser.language(from: materialized)
                                    let positionMapper = SDTPositionMapper(structure: materialized)
                                    DispatchQueue.main.async { [weak manager] in
                                        guard let manager, manager.documentLoadingGeneration == generation else { return }
                                        manager.positionMapper = positionMapper
                                        manager.store(segments: segments, language: language)
                                        manager.documentLoaded = true
                                        DDLogInfo("SpeechManager: built \(manager.paragraphs.count) paragraph(s) from \(segments.count) SDT segment(s) in \(CFAbsoluteTimeGetCurrent() - start)")
                                        completion(true)
                                    }
                                    return
                                }
                                let parsed = SpeechDocumentParser.parse(materialized: materialized)
                                DispatchQueue.main.async { [weak manager] in
                                    guard let manager, manager.documentLoadingGeneration == generation else { return }
                                    manager.store(parsed)
                                    manager.documentLoaded = true
                                    DDLogInfo("SpeechManager: extracted \(manager.paragraphs.count) paragraph(s) in \(CFAbsoluteTimeGetCurrent() - start)")
                                    completion(true)
                                }
                            }

                        case .fullText, .recognizerData:
                            DDLogError("SpeechManager: SDT extraction result invalid")
                            manager.speechWorker = nil
                            completion(false)
                        }
                    }
                })
                .disposed(by: manager.playbackDisposeBag)
        }

        func startPlayback(target: StartTarget, manager: SpeechManager<Delegate>) {
            guard let delegate = manager.delegate else {
                manager.state.accept(.stopped)
                return
            }

            // Targets which resolve against a page of their own, without looking up the reader's current page. They
            // fall through to the default behavior below when they can't be resolved.
            switch target {
            case .resume(.pdf(let storedPage, let rects)):
                // A stored PDF position is the geometry of the sentence that was being read, so it resolves against
                // that page like a long press does — reading restarts at the beginning of that sentence. The rects
                // don't resolve when the page has no readable text with geometry any more.
                guard let rect = rects.first, let page = delegate.pageIndex(forStructuredDocumentTextPage: storedPage),
                      let offset = closestSentenceStartOffset(to: CGPoint(x: rect.minX, y: rect.midY), onPage: page, manager: manager)
                else { break }
                // The sentence can be on a page the reader isn't showing (it was stored in an earlier session, or by
                // another device), so bring that page into view and read there instead of where the reader is.
                if page != delegate.getCurrentPageIndex() {
                    delegate.focusPage(page)
                }
                beginPlayback(page: page, startOffset: offset, manager: manager)
                return

            case .closestSentence(let point, let pressedPage):
                // A long press in the document maps to a point on a specific page (not necessarily the delegate's
                // current page), so it resolves against that page's geometry directly. The offset is missing when the
                // page has no readable text with geometry.
                guard let offset = closestSentenceStartOffset(to: point, onPage: pressedPage, manager: manager) else { break }
                beginPlayback(page: pressedPage, startOffset: offset, manager: manager)
                return

            case .pageTextOffset(let selectedPage, let map) where manager.paragraphIndicesByPage[selectedPage]?.isEmpty == false:
                // A PSPDFKit text selection maps to a page-text offset on the page the selection was made on, which is
                // not necessarily the delegate's current page, so it resolves against that page's text directly.
                let selectedSegments = manager.segments(forPage: selectedPage)
                let selectionOffset = map(pageText(forPage: selectedPage, manager: manager))
                beginPlayback(page: selectedPage, startOffset: sentenceStartOffset(for: selectionOffset, in: selectedSegments), manager: manager)
                return

            case .documentStart:
                // Paragraphs are in reading order. Without any, there is nothing to read and the default below stops.
                guard let paragraph = manager.paragraphs.first else { break }
                if paragraph.page != delegate.getCurrentPageIndex() {
                    delegate.focusPage(paragraph.page)
                }
                beginPlayback(page: paragraph.page, startOffset: paragraph.pageOffset, manager: manager)
                return

            case .currentPage, .pageTextOffset, .readerSelection, .resume:
                break
            }

            let currentIndex = delegate.getCurrentPageIndex()
            guard let page = firstReadablePage(atOrAfter: currentIndex, manager: manager) else {
                DDLogWarn("SpeechManager: no readable content to play")
                manager.state.accept(.stopped)
                return
            }

            switch target {
            case .readerSelection(let source):
                // Reading mode of a PDF reports a selection as the PDF rects of its lines.
                if case .pdf(let pageIndex, let rects)? = ReadAloudResumePosition(json: source) {
                    beginPlayback(atPDFPageIndex: pageIndex, rects: rects, page: page, manager: manager)
                } else {
                    beginPlayback(atSourcePosition: source, page: page, manager: manager)
                }

            case .resume(.reader(let source)):
                beginPlayback(atSourcePosition: source, page: page, manager: manager)

            case .resume(.pdf(let pageIndex, let rects)):
                // A PDF position which didn't resolve against the page geometry above.
                beginPlayback(atPDFPageIndex: pageIndex, rects: rects, page: page, manager: manager)

            case .currentPage, .pageTextOffset, .closestSentence, .documentStart:
                beginPlaybackAtReaderPosition(page: page, manager: manager)
            }

            /// Begins playback at the start of the sentence that the PDF position `rects` (on SDT page `pageIndex`) starts in, in reading
            /// mode of a PDF. Reading mode has no page geometry of its own, it looks the sentence up through the position mapper instead,
            /// at the point the PDF reader resolves a position at: the glyph closest to the start of the first line. Like in the PDF reader,
            /// only glyphs of text that is read aloud count. Text that isn't (a watermark, say) can overlap the lines, and so can glyphs of
            /// adjacent lines, so matching all glyphs in the rects could start at text before the position.
            func beginPlayback(atPDFPageIndex pageIndex: Int, rects: [CGRect], page: Delegate.Index, manager: SpeechManager<Delegate>) {
                let segments = manager.segments(forPage: page)
                guard let rect = rects.first,
                      let textPoint = manager.positionMapper?.closestTextPoint(
                          to: CGPoint(x: rect.minX, y: rect.midY),
                          onPage: pageIndex,
                          where: SpeechDocumentParser.sdtSpanContainmentTest(for: segments)
                      ),
                      let offset = SpeechDocumentParser.pageTextOffset(forSDTPositionStart: textPoint, in: segments)
                else {
                    beginPlaybackAtReaderPosition(page: page, manager: manager)
                    return
                }
                beginPlayback(page: page, startOffset: sentenceStartOffset(for: offset, in: segments), manager: manager)
            }

            /// Begins playback at the start of the sentence at `source`. A text selection (or a stored reader position, which is the same kind
            /// of source position) is mapped here, and not when the user picked the action, because the position mapper is created with the
            /// paragraphs while the document loads, just above.
            func beginPlayback(atSourcePosition source: ReaderSourcePosition, page: Delegate.Index, manager: SpeechManager<Delegate>) {
                guard let position = manager.positionMapper?.sdtPosition(for: source),
                      let offset = pageTextOffset(forSDTPosition: position, onPage: page, manager: manager)
                else {
                    // The position couldn't be mapped, or covers no read-aloud segment (an image, say).
                    beginPlaybackAtReaderPosition(page: page, manager: manager)
                    return
                }
                beginPlayback(page: page, startOffset: sentenceStartOffset(for: offset, in: manager.segments(forPage: page)), manager: manager)
            }

            /// Returns the first readable page (one that has paragraphs) at or after `index`, or nil if there is none.
            func firstReadablePage(atOrAfter index: Delegate.Index, manager: SpeechManager<Delegate>) -> Delegate.Index? {
                if manager.paragraphIndicesByPage[index]?.isEmpty == false {
                    return index
                }
                return manager.nextReadablePage(after: index)
            }

            /// The page's readable text (paragraphs joined by a blank line), derived on demand.
            func pageText(forPage page: Delegate.Index, manager: SpeechManager<Delegate>) -> String {
                return (manager.paragraphIndicesByPage[page] ?? []).map { manager.paragraphs[$0].text }.joined(separator: SpeechDocumentParser.segmentSeparator)
            }

            /// Snaps a page-text offset back to the start of the sentence containing it, so that a target derived from a
            /// user's pick (a text selection, a long press) begins at the sentence's beginning rather than mid-sentence.
            /// Falls back to the offset itself when no sentence covers it.
            func sentenceStartOffset(for offset: Int, in segments: [SpeechDocumentParser.Segment]) -> Int {
                return SpeechDocumentParser.unitRange(containing: offset, granularity: .sentence, in: segments)?.location ?? offset
            }

            /// The page-text offset of the start of the sentence closest to `point` (PDF coordinate space) on `page`, so
            /// that reading begins at the sentence's beginning rather than mid-sentence. Nil when the page has no
            /// readable geometry.
            func closestSentenceStartOffset(to point: CGPoint, onPage page: Delegate.Index, manager: SpeechManager<Delegate>) -> Int? {
                let segments = manager.segments(forPage: page)
                guard let offset = SpeechDocumentParser.closestPageTextOffset(to: point, in: segments) else { return nil }
                return sentenceStartOffset(for: offset, in: segments)
            }

            /// The page-text offset of the read-aloud segment covering `position` on `page`. Nil when no segment reaches
            /// the position. The caller snaps it to a sentence start, because the reader's segmentation doesn't have to
            /// line up with `TextTokenizer`'s and a selection can start mid-segment.
            func pageTextOffset(forSDTPosition position: SDTPosition, onPage page: Delegate.Index, manager: SpeechManager<Delegate>) -> Int? {
                return SpeechDocumentParser.pageTextOffset(forSDTPositionStart: position.start, in: manager.segments(forPage: page))
            }

            /// Begins playback near where the reader currently is. The in-view block index is read fresh at play time
            /// (async for HTML/EPUB; immediately nil for PDF, which starts at the top of the readable page).
            func beginPlaybackAtReaderPosition(page: Delegate.Index, manager: SpeechManager<Delegate>) {
                guard let delegate = manager.delegate else {
                    manager.state.accept(.stopped)
                    return
                }
                delegate.readAloudVisibleStartBlockIndex { [weak manager] blockIndex in
                    guard let manager, manager.state.value == .initializing else { return }
                    let offset = startOffset(forVisibleBlockIndex: blockIndex, page: page, manager: manager)
                    beginPlayback(page: page, startOffset: offset, manager: manager)
                }
            }

            /// The page-text offset of the first paragraph on `page` that reaches `blockIndex` — mirrors the reader's
            /// `findSegmentIndexForSDTPosition` (first paragraph whose last SDT span ends at or past the target block).
            /// Returns 0 when there is no in-view block or no paragraph reaches it (start at the beginning of the page).
            func startOffset(forVisibleBlockIndex blockIndex: Int?, page: Delegate.Index, manager: SpeechManager<Delegate>) -> Int {
                guard let blockIndex else { return 0 }
                let indices = manager.paragraphIndicesByPage[page] ?? []
                guard let index = indices.first(where: { (manager.paragraphs[$0].sdtSpans.last?.end.first ?? .min) >= blockIndex }) else { return 0 }
                return manager.paragraphs[index].pageOffset
            }

            /// Resolves `startOffset` (page-text offset) to a paragraph on `page` and begins speaking there.
            func beginPlayback(page: Delegate.Index, startOffset: Int, manager: SpeechManager<Delegate>) {
                guard let (paragraphIndex, offset) = manager.resolveParagraph(atPageTextOffset: startOffset, page: page) else {
                    manager.state.accept(.stopped)
                    return
                }
                if manager.shouldStartPaused {
                    manager.prepareSpeaking(paragraphIndex: paragraphIndex, offset: offset)
                } else {
                    manager.startSpeaking(paragraphIndex: paragraphIndex, offset: offset, reportPageChange: false)
                }
            }
        }
    }

    /// Stores parsed paragraphs, mapping structured-document-text page indices to the delegate's page index type and
    /// building the per-page index lookup. Paragraphs whose page is out of bounds are dropped.
    private func store(_ parsed: SpeechDocumentParser.ParsedDocument) {
        guard let delegate else { return }
        var paragraphs: [SpeechParagraph] = []
        var indicesByPage: [Delegate.Index: [Int]] = [:]
        for paragraph in parsed.paragraphs {
            guard let page = delegate.pageIndex(forStructuredDocumentTextPage: paragraph.page) else { continue }
            let index = paragraphs.count
            paragraphs.append(SpeechParagraph(text: paragraph.text, page: page, pageOffset: paragraph.pageOffset, rects: paragraph.rects, charRects: paragraph.charRects))
            indicesByPage[page, default: []].append(index)
        }
        self.paragraphs = paragraphs
        paragraphIndicesByPage = indicesByPage
        documentLanguage = parsed.language
    }

    /// Stores paragraphs built from SDT read-aloud segments (HTML/EPUB, see `SDTReadAloudSegments`). Consecutive segments
    /// are grouped into a paragraph at each `isParagraphStart`; a paragraph's text is its segments joined by a space, and
    /// each segment's character range within that text plus its reader SDT position is recorded as an `SDTSpan` so a
    /// selected text range can be turned into an annotation. All content lives on structured-document-text page 0
    /// (HTML/EPUB has no page geometry).
    private func store(segments: [SDTSpeechSegment], language: String?) {
        guard let delegate, let page = delegate.pageIndex(forStructuredDocumentTextPage: 0) else {
            paragraphs = []
            paragraphIndicesByPage = [:]
            documentLanguage = language
            return
        }

        var storedParagraphs: [SpeechParagraph] = []
        var pageLength = 0
        var text = ""
        var spans: [SpeechDocumentParser.SDTSpan] = []

        func flush() {
            guard !text.isEmpty else { return }
            let offset = pageLength == 0 ? 0 : pageLength + SpeechDocumentParser.segmentSeparator.count
            pageLength = offset + text.count
            storedParagraphs.append(SpeechParagraph(text: text, page: page, pageOffset: offset, rects: [], charRects: [], sdtSpans: spans))
            text = ""
            spans = []
        }

        for segment in segments {
            guard !segment.text.isEmpty else { continue }
            if segment.isParagraphStart {
                flush()
            }
            if !text.isEmpty {
                text += " "
            }
            let start = text.count
            text += segment.text
            spans.append(SpeechDocumentParser.SDTSpan(range: NSRange(location: start, length: text.count - start), start: segment.start, end: segment.end))
        }
        flush()

        paragraphs = storedParagraphs
        paragraphIndicesByPage = [page: Array(storedParagraphs.indices)]
        documentLanguage = language
    }

    func pause() {
        processor.pause()
    }

    func resume() {
        if isPausedBeforePlayback, let position, position.paragraphIndex < paragraphs.count {
            // Session was started paused, so nothing has played yet. Start at the current position, which may have been moved by navigation while paused.
            isPausedBeforePlayback = false
            startSpeaking(paragraphIndex: position.paragraphIndex, offset: position.range.location, reportPageChange: false)
        } else if processor.canResume {
            processor.resume()
        } else {
            start(.currentPage)
        }
    }

    func stop() {
        let wasPausedBeforePlayback = isPausedBeforePlayback
        isPausedBeforePlayback = false
        shouldStartPaused = false
        processor.stop()
        // A session which hasn't played yet has nothing to stop in the processor, which then doesn't report the stop.
        if wasPausedBeforePlayback && !state.value.isStopped {
            state.accept(.stopped)
        }
    }

    func set(voice: SpeechVoice, preferredLanguage: String?) {
        switch voice {
        case .local(let voice):
            if let processor = processor as? LocalVoiceProcessor {
                processor.set(voice: voice, preferredLanguage: preferredLanguage)
            } else {
                let _processor = LocalVoiceProcessor(
                    language: preferredLanguage,
                    detectedLanguage: processor.detectedLanguage,
                    speechRateModifier: processor.speechRateModifier,
                    delegate: self
                )
                _processor.set(voice: voice, preferredLanguage: preferredLanguage)
                processor = _processor
                remainingTime.accept(nil)
                nowPlayingManager.reconfigureAudioSession()
            }

        case .remote(let voice):
            if let processor = processor as? RemoteVoiceProcessor {
                processor.set(voice: voice, preferredLanguage: preferredLanguage)
            } else {
                let _processor = RemoteVoiceProcessor(
                    language: preferredLanguage,
                    detectedLanguage: processor.detectedLanguage,
                    tier: voice.tier,
                    speechRateModifier: processor.speechRateModifier,
                    delegate: self,
                    remoteVoicesController: remoteVoicesController
                )
                _processor.set(voice: voice, preferredLanguage: preferredLanguage)
                processor = _processor
                nowPlayingManager.reconfigureAudioSession()
            }
        }
    }

    func set(rateModifier: Float) {
        processor.speechRateModifier = rateModifier
        Defaults.shared.speechRate = rateModifier
    }

    // MARK: - Highlight Session

    /// Starts a highlight session. Returns the initial text and page index, and shows a temporary highlight in the document.
    func startHighlightSession() -> (text: String, pageIndex: Delegate.Index)? {
        guard state.value.isSpeaking || state.value.isPaused, let position, position.paragraphIndex < paragraphs.count else { return nil }
        let paragraph = paragraphs[position.paragraphIndex]
        let voiceInfo: HighlightVoiceInfo
        switch processor.speechVoice {
        case .remote(let remoteVoice):
            let granularity: NLTokenUnit = remoteVoice.granularity == .paragraph ? .paragraph : .sentence
            voiceInfo = .remote(granularity: granularity, audioProgress: processor.segmentAudioProgress, elapsedTime: processor.segmentAudioElapsedTime)

        case .local:
            voiceInfo = .local

        case .none:
            return nil
        }

        guard let result = highlightSessionManager.startSession(
            voiceInfo: voiceInfo,
            position: paragraph.pageOffset + position.range.location,
            segments: segments(forPage: paragraph.page),
            pageIndex: paragraph.page
        ) else { return nil }

        notifyAnnotationPreviewChanged(result)
        return result
    }

    func moveHighlightForward() -> (text: String, pageIndex: Delegate.Index)? {
        guard let result = highlightSessionManager.moveForward() else { return nil }
        notifyAnnotationPreviewChanged(result)
        return result
    }

    func moveHighlightBackward() -> (text: String, pageIndex: Delegate.Index)? {
        guard let result = highlightSessionManager.moveBackward() else { return nil }
        notifyAnnotationPreviewChanged(result)
        return result
    }

    func extendHighlightForward() -> (text: String, pageIndex: Delegate.Index)? {
        guard let result = highlightSessionManager.extendForward() else { return nil }
        notifyAnnotationPreviewChanged(result)
        return result
    }

    func extendHighlightBackward() -> (text: String, pageIndex: Delegate.Index)? {
        guard let result = highlightSessionManager.extendBackward() else { return nil }
        notifyAnnotationPreviewChanged(result)
        return result
    }

    private func notifyAnnotationPreviewChanged(_ result: (text: String, pageIndex: Delegate.Index)) {
        guard let position = highlightSessionPosition() else { return }
        delegate?.annotationPreviewChanged(
            position: position,
            pageIndex: result.pageIndex,
            tool: highlightSessionManager.annotationTool,
            color: highlightSessionManager.annotationColor
        )
    }

    /// Position of the current highlight session's selection for the delegate: reader SDT positions for HTML/EPUB, PDF
    /// geometry otherwise. Nil when there is no session.
    private func highlightSessionPosition() -> ReadAloudPosition? {
        guard let session = highlightSessionManager.session else { return nil }
        if let sdt = SpeechDocumentParser.sdtPositionRange(forRange: session.range, in: session.segments) {
            return .htmlEpub(sdtStart: sdt.start, sdtEnd: sdt.end)
        }
        return .pdf(rects: SpeechDocumentParser.pdfLineRects(forRange: session.range, in: session.segments))
    }

    func setHighlightAnnotationTool(_ tool: AnnotationTool) {
        highlightSessionManager.annotationTool = tool
        highlightSessionManager.startInactivityTimer()
    }

    func setHighlightAnnotationColor(_ color: String) {
        highlightSessionManager.annotationColor = color
        highlightSessionManager.startInactivityTimer()
    }

    func stopHighlightInactivityTimer() {
        highlightSessionManager.stopInactivityTimer()
    }

    func startHighlightInactivityTimer() {
        highlightSessionManager.startInactivityTimer()
    }

    var highlightAnnotationTool: AnnotationTool {
        highlightSessionManager.annotationTool
    }

    var highlightAnnotationColor: String {
        highlightSessionManager.annotationColor
    }

    /// The reader SDT position range of the current highlight session's selection, if any. Lets the reader re-style the
    /// live preview when the annotation tool or color changes mid-session (HTML/EPUB).
    var currentHighlightSDTRange: (start: [Int], end: [Int])? {
        guard let session = highlightSessionManager.session else { return nil }
        return SpeechDocumentParser.sdtPositionRange(forRange: session.range, in: session.segments)
    }

    func endHighlightSession() {
        // Capture the position before `endSession()` clears the session. This is the single point at which the
        // annotation is created (and thus written to the DB and synced) — never during move/extend or on cancel.
        let position = highlightSessionPosition()
        if let result = highlightSessionManager.endSession(), let position {
            delegate?.createAnnotation(
                ofType: highlightSessionManager.annotationTool,
                color: highlightSessionManager.annotationColor,
                position: position,
                onPage: result.pageIndex
            )
        }
        delegate?.clearAnnotationPreview()
    }

    func cancelHighlightSession() {
        highlightSessionManager.cancelSession()
        delegate?.clearAnnotationPreview()
    }

    /// Downgrades the voice to a lower tier and continues playback.
    /// - If currently using premium remote voice, switches to standard remote voice
    /// - If currently using standard remote voice, switches to local voice
    /// - If already using local voice, does nothing
    func downgradeVoiceTierAndContinue() {
        guard let voice else { return }

        switch voice {
        case .remote(let remoteVoice):
            switch remoteVoice.tier {
            case .premium:
                // Downgrade from premium to standard
                guard let remoteProcessor = processor as? RemoteVoiceProcessor else {
                    downgradeToLocalVoice()
                    return
                }
                remoteProcessor.standardVoice(for: processor.language)
                    .observe(on: MainScheduler.instance)
                    .subscribe(
                        onSuccess: { [weak self, weak remoteProcessor] standardVoice in
                            guard let self, let remoteProcessor,
                                  let currentProcessor = processor as? RemoteVoiceProcessor,
                                  currentProcessor === remoteProcessor,
                                  self.voice == .remote(remoteVoice),
                                  state.value.isOutOfCredits
                            else { return }
                            guard let standardVoice else {
                                // The catalogue loaded successfully, but it has no standard voice for this language.
                                downgradeToLocalVoice()
                                return
                            }
                            Defaults.shared.remoteVoiceTier = .standard
                            remoteProcessor.set(voice: standardVoice, preferredLanguage: remoteProcessor.preferredLanguage)
                            resume()
                        },
                        onFailure: { error in
                            // Don't treat a failed catalogue request as proof that no standard voice is available.
                            DDLogError("SpeechManager: can't load standard voice for downgrade - \(error)")
                        }
                    )
                    .disposed(by: playbackDisposeBag)

            case .standard:
                // Downgrade from standard to local voice
                downgradeToLocalVoice()
            }

        case .local:
            // Already at lowest tier, nothing to downgrade to
            break
        }

        func downgradeToLocalVoice() {
            Defaults.shared.remoteVoiceTier = nil
            let newProcessor = LocalVoiceProcessor(
                language: processor.preferredLanguage,
                detectedLanguage: processor.detectedLanguage,
                speechRateModifier: processor.speechRateModifier,
                delegate: self
            )
            let voice = VoiceUtility.findLocalVoice(for: processor.language) ?? AVSpeechSynthesisVoice(language: "en-US")!
            newProcessor.set(voice: voice, preferredLanguage: processor.preferredLanguage)
            processor = newProcessor
            remainingTime.accept(nil)
            nowPlayingManager.reconfigureAudioSession()
            resume()
        }
    }

    /// Returns the next readable page after `index`, skipping pages without readable content, or nil.
    private func nextReadablePage(after index: Delegate.Index) -> Delegate.Index? {
        guard let delegate else { return nil }
        var current = index
        while let next = delegate.getNextPageIndex(from: current) {
            if paragraphIndicesByPage[next]?.isEmpty == false {
                return next
            }
            current = next
        }
        return nil
    }

    /// Navigates forward with tap coalescing: a single call skips by sentence, two calls in quick succession skip by paragraph.
    func navigateForward() {
        coalesceNavigation(.forward)
    }

    /// Navigates backward with tap coalescing: a single call skips by sentence, two calls in quick succession skip by paragraph.
    func navigateBackward() {
        coalesceNavigation(.backward)
    }

    /// Coalesces rapid navigation taps so that a single tap skips by sentence and a double tap skips by paragraph.
    /// The first tap schedules a sentence skip after `navigationMultiTapInterval`; a second tap in the same direction
    /// within that window cancels it and performs a single paragraph skip instead, so a double tap moves by exactly
    /// one paragraph. A tap in the opposite direction flushes the pending sentence skip immediately and starts a new window.
    private func coalesceNavigation(_ direction: NavigationDirection) {
        if let pending = pendingNavigation {
            pending.workItem.cancel()
            pendingNavigation = nil
            if pending.direction == direction {
                navigate(direction, by: .paragraph, manager: self)
                return
            }
            navigate(pending.direction, by: .sentence, manager: self)
        }
        // This tap moves to another position after the multi-tap window, so the current one (including the one just flushed
        // above) doesn't need to be spoken anymore.
        processor.cancelNavigationSpeech()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pendingNavigation = nil
            navigate(direction, by: .sentence, manager: self)
        }
        pendingNavigation = (direction, workItem)
        DispatchQueue.main.asyncAfter(deadline: .now() + navigationMultiTapInterval, execute: workItem)

        // The work item above holds the pending skip, so this takes the manager rather than capturing it — the manager
        // stores the work item, and capturing would make that a cycle until the item fires.
        func navigate(_ direction: NavigationDirection, by unit: NLTokenUnit, manager: SpeechManager<Delegate>) {
            switch direction {
            case .forward:
                manager.forward(by: unit, debounceInterval: manager.multiTapNavigationDebounceInterval)

            case .backward:
                manager.backward(by: unit, debounceInterval: manager.multiTapNavigationDebounceInterval)
            }
        }
    }

    /// Moves forward by given unit. The highlight moves immediately, the remote voice speaks after `debounceInterval`.
    func forward(by unit: NLTokenUnit, debounceInterval: TimeInterval = navigationDebounceInterval) {
        guard let position, position.paragraphIndex < paragraphs.count else { return }
        if unit == .paragraph {
            move(toParagraph: position.paragraphIndex + 1, offset: 0, debounceInterval: debounceInterval)
            return
        }
        // Sentences are detected within the current paragraph's text, so they never span a paragraph boundary.
        let paragraph = paragraphs[position.paragraphIndex]
        let currentEnd = position.range.location + position.range.length
        if let next = TextTokenizer.nextSentenceStart(after: currentEnd, in: paragraph.text), next < paragraph.text.count {
            move(toParagraph: position.paragraphIndex, offset: next, debounceInterval: debounceInterval)
        } else {
            move(toParagraph: position.paragraphIndex + 1, offset: 0, debounceInterval: debounceInterval)
        }
    }

    /// Moves backward by given unit. The highlight moves immediately, the remote voice speaks after `debounceInterval`.
    func backward(by unit: NLTokenUnit, debounceInterval: TimeInterval = navigationDebounceInterval) {
        guard let position, position.paragraphIndex < paragraphs.count else { return }
        let paragraph = paragraphs[position.paragraphIndex]
        if unit == .paragraph {
            // A back press within a paragraph returns to its start; at the start it moves to the previous paragraph.
            move(toParagraph: position.range.location > 0 ? position.paragraphIndex : position.paragraphIndex - 1, offset: 0, debounceInterval: debounceInterval)
            return
        }
        if let previous = TextTokenizer.previousSentenceStart(before: position.range.location, in: paragraph.text) {
            move(toParagraph: position.paragraphIndex, offset: previous, debounceInterval: debounceInterval)
        } else if position.paragraphIndex > 0 {
            // At the first sentence of the paragraph: go to the previous paragraph's last sentence.
            let previousParagraph = paragraphs[position.paragraphIndex - 1]
            let lastSentence = TextTokenizer.previousSentenceStart(before: previousParagraph.text.count, in: previousParagraph.text) ?? 0
            move(toParagraph: position.paragraphIndex - 1, offset: lastSentence, debounceInterval: debounceInterval)
        } else if position.range.location != 0 {
            move(toParagraph: position.paragraphIndex, offset: 0, debounceInterval: debounceInterval)
        } else {
            stop()
        }
    }

    /// Moves to a paragraph position: updates the highlight, restarts playback (unless paused), and focuses the page.
    /// Stops when the target index is out of bounds (start/end of document).
    private func move(toParagraph index: Int, offset: Int, debounceInterval: TimeInterval) {
        guard index >= 0, index < paragraphs.count else {
            stop()
            return
        }
        DDLogInfo("SpeechManager: move to paragraph \(index), offset \(offset)")
        moveTo(paragraphIndex: index, offset: offset)
        if !state.value.isPaused {
            startSpeaking(paragraphIndex: index, offset: offset, reportPageChange: false, debounceInterval: debounceInterval)
        }
        delegate?.focusPage(paragraphs[index].page)

        /// Updates the current position and highlight for a paragraph offset, without starting playback.
        /// Used when navigating while paused, and to seed the highlight before playback resumes.
        func moveTo(paragraphIndex index: Int, offset: Int) {
            guard index < paragraphs.count else { return }
            let paragraph = paragraphs[index]
            guard let sentence = TextTokenizer.findSentence(startingAt: offset, in: paragraph.text) else { return }

            let previousPage = currentPage(ofParagraph: position?.paragraphIndex)
            let pageDidChange = previousPage != paragraph.page
            let granularity = highlightGranularity

            // Keep the existing highlight range if we're still inside it (same paragraph and granularity).
            let isInCurrentHighlight: Bool
            if let position, position.paragraphIndex == index, position.highlightRange.length > 0, position.highlightGranularity == granularity {
                isInCurrentHighlight = NSLocationInRange(offset, position.highlightRange)
            } else {
                isInCurrentHighlight = false
            }

            let newHighlightRange: NSRange
            let highlightText: String?
            if isInCurrentHighlight, let position {
                newHighlightRange = position.highlightRange
                highlightText = nil
            } else {
                let unit = findHighlightUnit(at: offset, in: paragraph.text, granularity: granularity)
                newHighlightRange = unit?.range ?? sentence.range
                highlightText = unit?.text ?? sentence.text
            }

            position = Position(paragraphIndex: index, range: sentence.range, highlightRange: newHighlightRange, highlightGranularity: granularity)
            processor.invalidateCurrentPlayback()

            if highlightText != nil {
                delegate?.readAloudHighlightChanged(position: highlightPosition(paragraph: paragraph, highlightRange: newHighlightRange), pageIndex: paragraph.page)
            }

            if pageDidChange, let previousPage {
                delegate?.moved(to: paragraph.page, from: previousPage)
            }
        }
    }

    /// Prepares a session started paused at given paragraph position: moves the position and highlight there, without speaking. Playback starts there
    /// on `resume()`.
    private func prepareSpeaking(paragraphIndex index: Int, offset: Int) {
        guard index < paragraphs.count else {
            stop()
            return
        }
        shouldStartPaused = false
        isPausedBeforePlayback = true
        let paragraph = paragraphs[index]
        let granularity = highlightGranularity
        let sentenceRange = TextTokenizer.findSentence(startingAt: offset, in: paragraph.text)?.range ?? NSRange(location: offset, length: 0)
        let highlightRange = findHighlightUnit(at: offset, in: paragraph.text, granularity: granularity)?.range ?? sentenceRange
        currentSpeakingPage = paragraph.page
        position = Position(paragraphIndex: index, range: sentenceRange, highlightRange: highlightRange, highlightGranularity: granularity)
        state.accept(.paused)
        // Highlight the sentence like playback would, so that the paused session shows where it continues.
        delegate?.readAloudHighlightChanged(position: highlightPosition(paragraph: paragraph, highlightRange: highlightRange), pageIndex: paragraph.page)
    }

    /// - parameter debounceInterval: See `VoiceProcessor.speak`.
    private func startSpeaking(paragraphIndex index: Int, offset: Int = 0, reportPageChange: Bool, debounceInterval: TimeInterval? = nil) {
        isPausedBeforePlayback = false
        guard index < paragraphs.count else {
            stop()
            return
        }
        let paragraph = paragraphs[index]
        let previousPage = currentPage(ofParagraph: position?.paragraphIndex)
        if position?.paragraphIndex != index {
            position = Position(paragraphIndex: index, range: NSRange(location: offset, length: 0), highlightRange: NSRange(), highlightGranularity: highlightGranularity)
        }
        if reportPageChange, let previousPage, previousPage != paragraph.page {
            delegate?.moved(to: paragraph.page, from: previousPage)
        }
        currentSpeakingPage = paragraph.page
        processor.speak(segments: segments(forPage: paragraph.page), startPageTextOffset: paragraph.pageOffset + offset, debounceInterval: debounceInterval)
    }

    private func currentPage(ofParagraph index: Int?) -> Delegate.Index? {
        guard let index, index < paragraphs.count else { return nil }
        return paragraphs[index].page
    }

    // MARK: - VoiceProcessorDelegate

    func goToNextPageIfAvailable() -> Bool {
        guard let position else { return false }
        let nextIndex = position.paragraphIndex + 1
        guard nextIndex < paragraphs.count else { return false }
        startSpeaking(paragraphIndex: nextIndex, offset: 0, reportPageChange: true)
        return true
    }

    func speechRangeWillChange(to range: NSRange) {
        guard let page = currentSpeakingPage, let (index, _) = resolveParagraph(atPageTextOffset: range.location, page: page) else { return }
        let paragraph = paragraphs[index]
        let intraLocation = min(max(0, range.location - paragraph.pageOffset), paragraph.text.count)
        let intraLength = min(range.length, paragraph.text.count - intraLocation)
        let intraRange = NSRange(location: intraLocation, length: intraLength)
        let granularity = highlightGranularity

        // Still within the current highlighted unit (same paragraph and granularity): just update the speech range.
        if let position, position.paragraphIndex == index, position.highlightGranularity == granularity, NSLocationInRange(intraLocation, position.highlightRange) {
            self.position = Position(paragraphIndex: index, range: intraRange, highlightRange: position.highlightRange, highlightGranularity: granularity)
            return
        }

        let unit = findHighlightUnit(at: intraLocation, in: paragraph.text, granularity: granularity)
        let newHighlightRange = unit?.range ?? intraRange
        position = Position(paragraphIndex: index, range: intraRange, highlightRange: newHighlightRange, highlightGranularity: granularity)

        if unit != nil {
            delegate?.readAloudHighlightChanged(position: highlightPosition(paragraph: paragraph, highlightRange: newHighlightRange), pageIndex: paragraph.page)
        }
    }
}

extension AVSpeechSynthesisVoice {
    var baseLanguage: String {
        if let index = language.firstIndex(of: "-") {
            return String(language[language.startIndex..<index])
        }
        return language
    }
}

private protocol VoiceProcessor {
    var speechVoice: SpeechVoice? { get }
    var preferredLanguage: String? { get }
    var detectedLanguage: String? { get set }
    var speechRateModifier: Float { get set }
    var canResume: Bool { get }
    /// Progress of current audio segment (0.0 to 1.0).
    var segmentAudioProgress: Float { get }
    /// Time elapsed since current audio segment started playing.
    var segmentAudioElapsedTime: TimeInterval { get }

    /// Checks whether a new playback session may start, before any document data is requested. Reports `nil` when
    /// playback may proceed, or the reason why it can't (a remote voice without credits left).
    func verifyPlaybackAllowed(completion: @escaping (SpeechState.OutOfCreditsReason?) -> Void)
    /// Starts speaking the page's `segments` (paragraphs, each with its page-text offset) from `startPageTextOffset`
    /// (a character offset within the page's readable text). The local voice speaks one segment per utterance;
    /// the remote voice reads them segment by segment. Forward/backward navigation passes a `debounceInterval`, which the
    /// remote voice waits for before speaking, since the user may navigate again right away. Otherwise it's `nil`.
    func speak(segments: [SpeechDocumentParser.Segment], startPageTextOffset: Int, debounceInterval: TimeInterval?)
    func pause()
    func resume()
    func stop()
    /// Cancels speech which waits for navigation to settle. Called on each forward/backward tap, since the navigation itself
    /// may be delayed. It always continues with `speak` or `stop`, unless paused.
    func cancelNavigationSpeech()
    /// Called when the speech position changes while paused (e.g., via forward/backward navigation).
    /// The processor should invalidate current playback state so that resume() starts from the new position.
    func invalidateCurrentPlayback()
}

extension VoiceProcessor {
    var language: String {
        return preferredLanguage ?? detectedLanguage ?? "en"
    }

    /// Local voices don't wait for navigation to settle.
    func cancelNavigationSpeech() {}

    /// Local voices are free, so playback can always start.
    func verifyPlaybackAllowed(completion: @escaping (SpeechState.OutOfCreditsReason?) -> Void) {
        completion(nil)
    }
}

private protocol VoiceProcessorDelegate: AnyObject {
    var state: BehaviorRelay<SpeechState> { get }
    var remainingTime: BehaviorRelay<TimeInterval?> { get }
    var speechRange: NSRange? { get }

    func goToNextPageIfAvailable() -> Bool
    func speechRangeWillChange(to range: NSRange)
}

private final class LocalVoiceProcessor: NSObject, VoiceProcessor {
    private struct PageData {
        // Text to read
        let text: String
        // Voice used for this page
        let voice: AVSpeechSynthesisVoice
    }

    private let synthesizer: AVSpeechSynthesizer
    private unowned let delegate: VoiceProcessorDelegate

    /// Segments (paragraphs) of the page being read.
    private var segments: [SpeechDocumentParser.Segment] = []
    /// The page-text offset where the current utterance begins.
    /// AVSpeechSynthesizer reports ranges relative to the utterance text, so we need this
    /// to convert back to page-text offsets.
    private var utteranceStartIndex: Int = 0
    private(set) var preferredLanguage: String?
    var detectedLanguage: String?
    private var voice: AVSpeechSynthesisVoice?
    private var shouldReloadUtteranceOnResume = false
    /// The utterance being spoken. Synthesizer callbacks for any other utterance are ignored: stopping an utterance
    /// to start another reports `didCancel`/`didFinish` (and possibly ranges) for the old one asynchronously.
    private var currentUtterance: AVSpeechUtterance?
    /// Background task identifier to keep the app alive during page transitions
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    var speechRateModifier: Float {
        didSet {
            utteranceChanged()
        }
    }
    var speechVoice: SpeechVoice? {
        return voice.flatMap({ .local($0) })
    }
    var canResume: Bool {
        return synthesizer.isPaused
    }
    var segmentAudioProgress: Float {
        // Local voice doesn't have audio-level segment tracking.
        // SpeechManager computes sentence progress from character position instead.
        return 0
    }
    var segmentAudioElapsedTime: TimeInterval {
        // Local voice plays the whole page as one utterance, so elapsed time is not meaningful per-segment.
        return 0
    }

    init(language: String?, detectedLanguage: String?, speechRateModifier: Float, delegate: VoiceProcessorDelegate) {
        preferredLanguage = language
        self.detectedLanguage = detectedLanguage
        self.speechRateModifier = speechRateModifier
        self.delegate = delegate
        synthesizer = AVSpeechSynthesizer()
        super.init()
        synthesizer.delegate = self
    }

    func speak(segments: [SpeechDocumentParser.Segment], startPageTextOffset: Int, debounceInterval: TimeInterval?) {
        currentUtterance = nil
        shouldReloadUtteranceOnResume = false
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }

        self.segments = segments
        // Local voice reads one paragraph per utterance, `didFinish` continues with the next one. A whole page can't be
        // one utterance: HTML/EPUB is a single page, and the system speech framework runs out of memory preprocessing
        // a whole book.
        guard let segment = segments.last(where: { $0.pageOffset <= startPageTextOffset }) ?? segments.first else {
            continueWithNextParagraph()
            return
        }

        // `startPageTextOffset` is a `Character` offset in the page text. Clamped so that an out-of-range offset degrades
        // to reading from the paragraph's start/end instead of trapping when the text is indexed.
        let startIndex = min(max(0, startPageTextOffset - segment.pageOffset), segment.text.count)
        let remainingText = String(segment.text[segment.text.index(segment.text.startIndex, offsetBy: startIndex)..<segment.text.endIndex])
        guard !remainingText.isEmpty else {
            continueWithNextParagraph()
            return
        }
        utteranceStartIndex = segment.pageOffset + startIndex

        // Language is detected once at session start, so the voice is resolved only the first time and then reused.
        // `self` is explicit because the local `voice(for:)` below shadows the property name.
        if self.voice == nil {
            self.voice = voice(for: remainingText)
        }

        let utterance = AVSpeechUtterance(string: remainingText)
        utterance.voice = self.voice
        utterance.rate = 0.5 * speechRateModifier
        currentUtterance = utterance
        synthesizer.speak(utterance)

        func voice(for text: String) -> AVSpeechSynthesisVoice {
            return VoiceUtility.findLocalVoice(for: language) ?? AVSpeechSynthesisVoice(language: "en-US")!
        }
    }

    func pause() {
        guard synthesizer.isSpeaking else { return }
        synthesizer.pauseSpeaking(at: .word)
    }

    func resume() {
        guard synthesizer.isPaused else { return }

        if !shouldReloadUtteranceOnResume {
            synthesizer.continueSpeaking()
        } else {
            reloadUtterance()
        }
    }

    func stop() {
        // Stops regardless of the synthesizer state, which doesn't cover the transition between paragraphs. Clearing the
        // current utterance ignores its cancel/finish callbacks, which would move us to another paragraph.
        currentUtterance = nil
        // Stops the current utterance and drops queued ones.
        synthesizer.stopSpeaking(at: .immediate)
        finishSpeaking()
    }

    func invalidateCurrentPlayback() {
        shouldReloadUtteranceOnResume = true
    }

    func set(voice: AVSpeechSynthesisVoice, preferredLanguage: String?) {
        guard self.voice?.identifier != voice.identifier else { return }
        self.preferredLanguage = preferredLanguage
        self.voice = voice
        utteranceChanged()
    }

    private func utteranceChanged() {
        if synthesizer.isPaused {
            shouldReloadUtteranceOnResume = true
        } else if synthesizer.isSpeaking {
            reloadUtterance()
        }
    }

    private func reloadUtterance() {
        guard !segments.isEmpty, let speechRange = delegate.speechRange else { return }
        if synthesizer.isSpeaking {
            synthesizer.pauseSpeaking(at: .immediate)
        }
        speak(segments: segments, startPageTextOffset: speechRange.location, debounceInterval: nil)
    }

    private func continueWithNextParagraph() {
        if !delegate.goToNextPageIfAvailable() {
            finishSpeaking()
        }
    }

    private func finishSpeaking() {
        segments = []
        utteranceStartIndex = 0
        voice = nil
        shouldReloadUtteranceOnResume = false
        currentUtterance = nil
        endBackgroundTask()
        // Stopping an already stopped session doesn't report the stop again.
        guard delegate.state.value != .stopped else { return }
        delegate.state.accept(.stopped)
    }

    // MARK: - Background Task

    private func beginBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "com.zotero.speech.pageTransition") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }
}

extension LocalVoiceProcessor: AVSpeechSynthesizerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        guard utterance === currentUtterance else { return }
        finishSpeaking()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didPause utterance: AVSpeechUtterance) {
        guard utterance === currentUtterance else { return }
        delegate.state.accept(.paused)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        guard utterance === currentUtterance else { return }
        endBackgroundTask()
        delegate.state.accept(.speaking)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didContinue utterance: AVSpeechUtterance) {
        guard utterance === currentUtterance else { return }
        endBackgroundTask()
        delegate.state.accept(.speaking)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard utterance === currentUtterance else { return }
        currentUtterance = nil

        // Keep the app alive while transitioning to the next paragraph in background
        beginBackgroundTask()
        continueWithNextParagraph()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        // A range of an old utterance would be offset by the current utterance's start.
        guard utterance === currentUtterance, characterRange.length > 0 else { return }
        // AVSpeechSynthesizer reports ranges in UTF-16 code units of the utterance text, while all speech offsets
        // (page/paragraph offsets, tokenizer ranges, per-character rects) are `Character` offsets. Convert to
        // `Character` offsets first, otherwise multi-unit graphemes (composed accents, emoji, math italics) make the
        // reported position drift ahead of the audio.
        guard let range = utterance.speechString.characterRange(fromUTF16Range: characterRange), range.length > 0 else { return }
        // The utterance text may be a substring of the original text starting at utteranceStartIndex, so the range is
        // adjusted to be relative to the original full text.
        let adjustedRange = NSRange(location: range.location + utteranceStartIndex, length: range.length)
        delegate.speechRangeWillChange(to: adjustedRange)
    }
}

private final class RemoteVoiceProcessor: NSObject, VoiceProcessor {
    enum Error: Swift.Error {
        case cancelled
        case missingVoices
        case endOfPage
    }

    /// Number of segments to keep preloaded ahead of current playback
    private static let preloadAheadCount = 2
    /// Interval for polling remaining credits from the server
    private static let creditPollInterval: TimeInterval = 60

    private unowned let delegate: VoiceProcessorDelegate
    private unowned let remoteVoicesController: RemoteVoicesController
    private var tier: RemoteVoice.Tier

    /// The current page's paragraph segments (text + page-text offset). The remote voice reads these segment by segment,
    /// splitting a segment into sentences with `TextTokenizer` when the voice's granularity is `.sentence`.
    private var segments: [SpeechDocumentParser.Segment] = []
    private(set) var preferredLanguage: String?
    var detectedLanguage: String?
    private var voice: RemoteVoice?
    private var player: AVAudioPlayer?
    private var allAvailableVoices: VoicesResponse?
    private var disposeBag = DisposeBag()
    /// Cache of downloaded audio data keyed by their text range
    private var segmentCache: [NSRange: Data] = [:]
    /// Set of ranges currently being loaded
    private var loadingSegments: Set<NSRange> = []
    /// Range that should start playing as soon as it's loaded (its own download or an in-progress preload). A download
    /// finishing for any other range (e.g. one skipped while paused) is only cached.
    private var pendingPlaybackRange: NSRange?
    private var shouldReloadOnResume = false
    private var debouncedSpeakWorkItem: DispatchWorkItem?
    /// Start of the next segment, delayed by the voice's sentence delay.
    private var nextSegmentWorkItem: DispatchWorkItem?
    /// Page-text offset where playback starts once the pending work finishes (voice loading, debounce, segment download,
    /// sentence delay). `nil` while audio of a segment is playing. Pausing while nothing plays keeps it, so that resume
    /// continues from there.
    private var pendingStartIndex: Int?
    private var creditPollTimer: Timer?
    /// Background task identifier to keep the app alive during segment transitions
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    var speechRateModifier: Float {
        didSet {
            player?.rate = speechRateModifier
        }
    }
    var speechVoice: SpeechVoice? {
        return voice.flatMap({ .remote($0) })
    }
    var canResume: Bool {
        return player != nil || pendingStartIndex != nil
    }
    var segmentAudioProgress: Float {
        guard let player, player.duration > 0 else { return 0 }
        return Float(player.currentTime / player.duration)
    }
    var segmentAudioElapsedTime: TimeInterval {
        return player?.currentTime ?? 0
    }

    init(language: String?, detectedLanguage: String?, tier: RemoteVoice.Tier, speechRateModifier: Float, delegate: VoiceProcessorDelegate, remoteVoicesController: RemoteVoicesController) {
        preferredLanguage = language
        self.detectedLanguage = detectedLanguage
        self.tier = tier
        self.speechRateModifier = speechRateModifier
        self.delegate = delegate
        self.remoteVoicesController = remoteVoicesController
        super.init()
    }

    // MARK: - Actions

    func set(voice: RemoteVoice, preferredLanguage: String?) {
        let voiceChanged = self.voice?.id != voice.id || tier != voice.tier
        tier = voice.tier
        self.preferredLanguage = preferredLanguage
        self.voice = voice

        if voiceChanged {
            stopPreloadingAndClearCache()
            delegate.remainingTime.accept(nil)
            loadCredits()
            if let player {
                if player.isPlaying {
                    player.pause()
                }
                shouldReloadOnResume = true
            }
        }
    }

    /// Attempts to resolve a standard voice, loading and caching the voice catalogue when needed.
    /// Returns nil only when a loaded catalogue has no matching standard voice; loading errors remain failures.
    func standardVoice(for language: String) -> Single<RemoteVoice?> {
        return loadAvailableVoices()
            .map({ VoiceUtility.findRemoteVoice(for: language, tier: .standard, response: $0) })
    }

    func speak(segments: [SpeechDocumentParser.Segment], startPageTextOffset: Int, debounceInterval: TimeInterval?) {
        // Immediate: stop current playback and update state
        if self.segments.map(\.text) != segments.map(\.text) || startPageTextOffset != 0 {
            stopPreloadingAndClearCache()
        }
        self.segments = segments
        if player?.isPlaying == true {
            player?.stop()
        }
        player = nil
        shouldReloadOnResume = false
        disposeBag = DisposeBag()
        // Disposing cancels the downloads, so they mustn't be waited for.
        loadingSegments.removeAll()
        pendingPlaybackRange = nil
        debouncedSpeakWorkItem?.cancel()
        debouncedSpeakWorkItem = nil
        nextSegmentWorkItem?.cancel()
        nextSegmentWorkItem = nil
        pendingStartIndex = startPageTextOffset

        // Start .loading state unless we're already .initializing
        if delegate.state.value != .initializing {
            delegate.state.accept(.loading)
        }

        // Start immediately so that there is no unnecessary delay, unless the user is navigating. If the voice is not known
        // yet, it's loaded immediately in any case.
        guard let debounceInterval, voice != nil else {
            loadVoiceAndStartSpeaking(startIndex: startPageTextOffset, processor: self)
            return
        }

        // Debounce navigation so rapid forward/backward taps don't trigger multiple network requests
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            loadVoiceAndStartSpeaking(startIndex: startPageTextOffset, processor: self)
        }
        debouncedSpeakWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)

        // The debounced work item above is stored by the processor, so this takes the processor rather than capturing
        // it — capturing would keep the processor alive until the item fires.
        func loadVoiceAndStartSpeaking(startIndex: Int, processor: RemoteVoiceProcessor) {
            // Language is detected once at session start, so the voice is resolved only the first time and then reused.
            let getVoice: Single<RemoteVoice>
            if let voice = processor.voice {
                getVoice = Single.just(voice)
            } else {
                getVoice = processor.loadVoice()
            }

            getVoice
                .observe(on: MainScheduler.instance)
                .subscribe(
                    onSuccess: { [weak processor] voice in
                        // Paused while the voice was loading, resume starts speaking.
                        guard let processor, processor.delegate.state.value != .paused else { return }
                        processor.startSpeaking(startIndex: startIndex, voice: voice)
                    },
                    onFailure: { [weak processor] error in
                        processor?.handleSpeechFailure(error: error)
                    }
                )
                .disposed(by: processor.disposeBag)
        }
    }

    func pause() {
        let state = delegate.state.value
        guard state.isSpeaking || state == .loading else { return }
        debouncedSpeakWorkItem?.cancel()
        debouncedSpeakWorkItem = nil
        stopCreditPollTimer()
        if let player, player.isPlaying {
            player.pause()
        } else {
            // Nothing is playing: the voice or a segment is loading, or it's the delay between sentences. Pending playback
            // is suspended, so that it doesn't start while paused (e.g. over voice samples in voice settings). Downloads
            // keep running and their segments are cached, see `handleSpeechSuccess(data:range:)`.
            nextSegmentWorkItem?.cancel()
            nextSegmentWorkItem = nil
            pendingPlaybackRange = nil
            pendingStartIndex = pendingStartIndex ?? delegate.speechRange?.location
            endBackgroundTask()
        }
        delegate.state.accept(.paused)
    }

    func resume() {
        guard delegate.state.value == .paused || delegate.state.value.isOutOfCredits else { return }

        if let player, !shouldReloadOnResume, pendingStartIndex == nil {
            player.play()
            delegate.state.accept(.speaking)
            startCreditPollTimer()
            return
        }

        // Paused while nothing was playing, or the voice or position changed while paused: playback starts again at the
        // position where it was supposed to continue, or at the new position.
        let startIndex = shouldReloadOnResume ? delegate.speechRange?.location : (pendingStartIndex ?? delegate.speechRange?.location)
        shouldReloadOnResume = false
        guard !segments.isEmpty, let startIndex else { return }
        player?.stop()
        player = nil
        if let voice {
            // Leaves the paused state first, segments loaded or failed while paused are handled as paused otherwise.
            delegate.state.accept(.loading)
            startCreditPollTimer()
            startSpeaking(startIndex: startIndex, voice: voice)
        } else {
            // Paused before the voice loaded.
            speak(segments: segments, startPageTextOffset: startIndex, debounceInterval: nil)
        }
    }

    func stop() {
        // Cancels voice, credit and segment requests (including preloading) before the stop is reported.
        disposeBag = DisposeBag()
        finishSpeaking()
    }

    func cancelNavigationSpeech() {
        debouncedSpeakWorkItem?.cancel()
        debouncedSpeakWorkItem = nil
    }

    func invalidateCurrentPlayback() {
        shouldReloadOnResume = true
    }

    private func stopPreloadingAndClearCache() {
        disposeBag = DisposeBag()
        segmentCache.removeAll()
        loadingSegments.removeAll()
        pendingPlaybackRange = nil
    }

    // MARK: - Background Task

    /// Begins a background task to keep the app alive during segment transitions.
    /// When audio finishes and the app is in the background, iOS may suspend it before the next segment
    /// can be downloaded and played. This gives us ~30 seconds to complete the transition.
    private func beginBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "com.zotero.speech.segmentTransition") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    // MARK: - Voices

    private func loadVoice() -> Single<RemoteVoice> {
        return loadAvailableVoices()
            .flatMap({ [weak self] allVoices in
                guard let self else {
                    return Single.error(Error.cancelled)
                }
                return resolveVoice(language: language, tier: tier, allVoices: allVoices)
            })
            .do(onSuccess: { [weak self] voice in
                self?.voice = voice
            })

        func resolveVoice(language: String, tier: RemoteVoice.Tier, allVoices: VoicesResponse) -> Single<RemoteVoice> {
            return Single.create { subscriber in
                if let voice = VoiceUtility.findRemoteVoice(for: language, tier: tier, response: allVoices) ?? allVoices.firstVoice(for: tier) {
                    subscriber(.success(voice))
                } else {
                    subscriber(.failure(Error.missingVoices))
                }
                return Disposables.create()
            }
        }
    }

    private func loadAvailableVoices() -> Single<VoicesResponse> {
        if let allAvailableVoices {
            return .just(allAvailableVoices)
        }
        return remoteVoicesController.loadVoices()
            .do(onSuccess: { [weak self] result in
                self?.allAvailableVoices = result.response
            })
            .map({ $0.response })
    }

    // MARK: - Speech

    private func startSpeaking(startIndex: Int, voice: RemoteVoice) {
        // Find the range for the segment at startIndex
        guard let range = findNextRange(startingAt: startIndex, voice: voice) else {
            handleSpeechFailure(error: Error.endOfPage)
            return
        }

        pendingStartIndex = range.location
        // Report the range immediately so the highlight updates without waiting for audio to load
        delegate.speechRangeWillChange(to: range)

        // Check if we already have the segment cached
        if let cachedData = segmentCache[range] {
            pendingPlaybackRange = nil
            handleSpeechSuccess(data: cachedData, range: range)
            ensureSegmentsPreloaded(after: range, voice: voice)
            return
        }

        // Check if this segment is already being loaded (preload in progress)
        if loadingSegments.contains(range) {
            // Mark this range as pending playback - it will start playing when the preload completes
            pendingPlaybackRange = range
            delegate.state.accept(.loading)
            return
        }

        // Load segment and start playing as soon as it's ready, while preloading others
        pendingPlaybackRange = range
        delegate.state.accept(.loading)
        startCreditPollTimer()
        loadAndPlaySegment(range: range, voice: voice)

        func loadAndPlaySegment(range: NSRange, voice: RemoteVoice) {
            // Mark as loading
            loadingSegments.insert(range)

            // Start loading the segment we need to play
            loadSegment(for: range, voice: voice)
                .observe(on: MainScheduler.instance)
                .subscribe(
                    onSuccess: { [weak self] data in
                        guard let self else { return }
                        loadingSegments.remove(range)
                        guard pendingPlaybackRange == range else {
                            // Another segment was requested in the meantime (e.g. skipped while paused), keep this one for later.
                            segmentCache[range] = data
                            return
                        }
                        pendingPlaybackRange = nil
                        // Play immediately
                        handleSpeechSuccess(data: data, range: range)
                        ensureSegmentsPreloaded(after: range, voice: voice)
                    },
                    onFailure: { [weak self] error in
                        guard let self else { return }
                        loadingSegments.remove(range)
                        // A failure of a segment which isn't requested anymore doesn't affect playback.
                        guard pendingPlaybackRange == range else { return }
                        pendingPlaybackRange = nil
                        handleSpeechFailure(error: error)
                    }
                )
                .disposed(by: disposeBag)

            // Start preloading next segments concurrently
            ensureSegmentsPreloaded(after: range, voice: voice)
        }
    }

    /// Returns the text to synthesize for a page-text range, extracted from the segment that contains it (ranges from
    /// `findNextRange` always lie within a single segment).
    private func loadSegment(for range: NSRange, voice: RemoteVoice) -> Single<Data> {
        guard let segmentText = text(forPageTextRange: range) else {
            return .error(Error.endOfPage)
        }
        return remoteVoicesController.downloadSound(forText: segmentText, voiceId: voice.id)

        func text(forPageTextRange range: NSRange) -> String? {
            for segment in segments where range.location >= segment.pageOffset && range.location < segment.pageOffset + segment.text.count {
                // Page text ranges are `Character` offsets, so the segment text is sliced in the same index space (as
                // opposed to `Range(_:in:)`, which would read `intra` as UTF-16 offsets).
                let intra = NSRange(location: range.location - segment.pageOffset, length: range.length)
                return segment.text.substring(atCharacterRange: intra)
            }
            return nil
        }
    }

    private func ensureSegmentsPreloaded(after currentRange: NSRange, voice: RemoteVoice) {
        // Calculate how many more segments we need to preload
        let currentlyBuffered = segmentCache.count + loadingSegments.count
        let segmentsToLoad = Self.preloadAheadCount - currentlyBuffered
        guard segmentsToLoad > 0 else { return }

        var nextIndex = currentRange.location + currentRange.length
        var loaded = 0

        while loaded < segmentsToLoad {
            guard let range = findNextRange(startingAt: nextIndex, voice: voice) else { break }

            // Skip if already cached or being loaded
            if segmentCache[range] != nil || loadingSegments.contains(range) {
                nextIndex = range.location + range.length
                continue
            }

            // Mark as loading and start download
            loadingSegments.insert(range)

            loadSegment(for: range, voice: voice)
                .observe(on: MainScheduler.instance)
                .subscribe(
                    onSuccess: { [weak self] data in
                        guard let self else { return }
                        loadingSegments.remove(range)
                        // Check if this segment was requested for playback while loading
                        if pendingPlaybackRange == range {
                            pendingPlaybackRange = nil
                            handleSpeechSuccess(data: data, range: range)
                        } else {
                            segmentCache[range] = data
                        }
                        ensureSegmentsPreloaded(after: range, voice: voice)
                    },
                    onFailure: { [weak self] error in
                        guard let self else { return }
                        loadingSegments.remove(range)
                        // If this was pending for playback, report the failure
                        if pendingPlaybackRange == range {
                            pendingPlaybackRange = nil
                            handleSpeechFailure(error: error)
                        }
                    }
                )
                .disposed(by: disposeBag)

            nextIndex = range.location + range.length
            loaded += 1
        }
    }

    private func handleSpeechSuccess(data: Data, range: NSRange) {
        guard delegate.state.value != .paused else {
            // Loaded while paused, played once reading resumes.
            segmentCache[range] = data
            return
        }
        // Remove this segment from cache since we're now playing it
        segmentCache.removeValue(forKey: range)
        play(data: data)
    }

    private func handleSpeechFailure(error: Swift.Error) {
        // A request which failed while paused is made again on resume.
        guard delegate.state.value != .paused else { return }
        if case Error.endOfPage = error {
            // Reached end of current page, try to go to next page
            // Background task is still active from audioPlayerDidFinishPlaying, keeping us alive for this transition
            if !delegate.goToNextPageIfAvailable() {
                finishSpeaking()
            }
        } else if let responseError = error as? AFResponseError,
                  case .responseValidationFailed(let reason) = responseError.error,
                  case .unacceptableStatusCode(let code) = reason,
                  code == 402 {
            // Out of credits - determine reason from response
            let outOfCreditsReason: SpeechState.OutOfCreditsReason
            if responseError.response.contains("daily_limit_exceeded") {
                outOfCreditsReason = .dailyLimitExceeded
            } else {
                outOfCreditsReason = .quotaExceeded
            }
            updateRemainingTimeDisplay(credits: (standard: 0, premium: 0))
            endBackgroundTask()
            delegate.state.accept(.outOfCredits(outOfCreditsReason))
        } else {
            DDLogError("RemoteVoiceProcessor: can't download sound - \(error)")
            endBackgroundTask()
            delegate.state.accept(.stopped)
        }
    }

    private func play(data: Data) {
        do {
            let audioPlayer = try AVAudioPlayer(data: data)
            audioPlayer.delegate = self
            audioPlayer.enableRate = true
            audioPlayer.rate = speechRateModifier
            audioPlayer.prepareToPlay()
            audioPlayer.play()
            player = audioPlayer
            pendingStartIndex = nil
            delegate.state.accept(.speaking)
            // Audio is now playing, safe to end the background task
            endBackgroundTask()
        } catch {
            DDLogError("RemoteVoiceProcessor: can't play audio - \(error)")
            endBackgroundTask()
            delegate.state.accept(.stopped)
        }
    }

    // MARK: - Credits

    /// Loads the credits remaining for the current tier and reports whether playback may start. A failed request
    /// doesn't block playback - the 402 handling in `handleSpeechFailure` still catches an exhausted balance.
    func verifyPlaybackAllowed(completion: @escaping (SpeechState.OutOfCreditsReason?) -> Void) {
        remoteVoicesController.loadCredits()
            .observe(on: MainScheduler.instance)
            .do(onSuccess: { [weak self] credits in
                self?.updateRemainingTimeDisplay(credits: credits)
            })
            .flatMap({ [weak self] credits -> Single<Bool> in
                guard let self else {
                    return Single.error(Error.cancelled)
                }
                switch tier {
                case .standard:
                    return Single.just(credits.standard == 0)

                case .premium:
                    return Single.just(credits.premium == 0)
                }
            })
            .flatMap({ [weak self] isOutOfCredits -> Single<Bool> in
                guard let self else {
                    return Single.error(Error.cancelled)
                }
                if isOutOfCredits && voice == nil {
                    // Load voice so that remaining out of credits functionality works.
                    return loadVoice()
                        .do(onSuccess: { [weak self] voice in
                            self?.voice = voice
                        })
                        .flatMap({ _ -> Single<Bool> in .just(isOutOfCredits) })
                } else {
                    return Single.just(isOutOfCredits)
                }
            })
            .subscribe(
                onSuccess: { isOutOfCredits in
                    completion(isOutOfCredits ? .quotaExceeded : nil)
                },
                onFailure: { error in
                    DDLogError("RemoteVoiceProcessor: could not load credits before playback - \(error)")
                    completion(nil)
                }
            )
            .disposed(by: disposeBag)
    }

    private func startCreditPollTimer() {
        guard creditPollTimer == nil else { return }
        // Load credits immediately
        loadCredits()
        // Then poll every 60 seconds
        creditPollTimer = Timer.scheduledTimer(withTimeInterval: Self.creditPollInterval, repeats: true) { [weak self] _ in
            self?.loadCredits()
        }
    }

    private func stopCreditPollTimer() {
        creditPollTimer?.invalidate()
        creditPollTimer = nil
    }

    private func loadCredits() {
        remoteVoicesController.loadCredits()
            .observe(on: MainScheduler.instance)
            .subscribe(
                onSuccess: { [weak self] credits in
                    self?.updateRemainingTimeDisplay(credits: credits)
                },
                onFailure: { error in
                    DDLogError("RemoteVoiceProcessor: could not load credits - \(error)")
                }
            )
            .disposed(by: disposeBag)
    }

    private func updateRemainingTimeDisplay(credits: (standard: Int, premium: Int)) {
        let tierCredits: Int
        switch tier {
        case .standard:
            tierCredits = credits.standard

        case .premium:
            tierCredits = credits.premium
        }

        if tierCredits == 0 {
            delegate.remainingTime.accept(0)
        } else if let voice {
            // Calculate remaining time from credits (creditsPerMinute means credits per minute of audio)
            let remainingTime = (TimeInterval(tierCredits) / TimeInterval(voice.creditsPerMinute)) * 60
            delegate.remainingTime.accept(remainingTime)
        }
    }

    // MARK: - Helpers

    private func findNextRange(startingAt index: Int, voice: RemoteVoice) -> NSRange? {
        // Segments are the structured-document-text paragraphs; sentences are detected within a single segment.
        if voice.granularity == .sentence {
            return SpeechDocumentParser.sentenceRange(startingAt: index, in: segments)
        }
        return SpeechDocumentParser.paragraphRange(startingAt: index, in: segments)
    }

    private func finishSpeaking() {
        debouncedSpeakWorkItem?.cancel()
        debouncedSpeakWorkItem = nil
        nextSegmentWorkItem?.cancel()
        nextSegmentWorkItem = nil
        pendingStartIndex = nil
        segments = []
        player?.stop()
        player = nil
        segmentCache.removeAll()
        loadingSegments.removeAll()
        pendingPlaybackRange = nil
        shouldReloadOnResume = false
        stopCreditPollTimer()
        endBackgroundTask()
        // Stopping an already stopped session doesn't report the stop again.
        guard delegate.state.value != .stopped else { return }
        delegate.state.accept(.stopped)
    }
}

extension RemoteVoiceProcessor: AVAudioPlayerDelegate {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard flag, !segments.isEmpty, let voice, let speechRange = delegate.speechRange else {
            finishSpeaking()
            return
        }

        // Keep the app alive while transitioning to the next segment in background
        beginBackgroundTask()
        let nextStartIndex = speechRange.location + speechRange.length

        let delay = voice.sentenceDelay > 0 ? TimeInterval(voice.sentenceDelay) / (1000.0 * TimeInterval(speechRateModifier)) : 0
        if delay == 0 {
            startSpeaking(startIndex: nextStartIndex, voice: voice)
        } else {
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                nextSegmentWorkItem = nil
                guard delegate.state.value.isSpeaking || delegate.state.value == .loading else { return }
                startSpeaking(startIndex: nextStartIndex, voice: voice)
            }
            nextSegmentWorkItem = workItem
            pendingStartIndex = nextStartIndex
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Swift.Error)?) {
        DDLogError("RemoteVoiceProcessor: decode error - \(String(describing: error))")
        finishSpeaking()
    }
}

// MARK: - SpeechPlaybackOwner

extension SpeechManager: SpeechPlaybackOwner {
    func playbackTakenOver() {
        DDLogInfo("SpeechManager: playback taken over by another session")
        // Reported first, so that the owner can tell the stop apart from a failure.
        onPlaybackTakenOver?()
        stopCompletely()
    }

    /// Stops playback together with everything working towards it, so that nothing of this session can produce audio or
    /// update Now Playing once another session plays: pending navigation, document extraction and parsing, voice
    /// downgrade, segment downloads and preloading, queued utterances.
    private func stopCompletely() {
        pendingNavigation?.workItem.cancel()
        pendingNavigation = nil
        cancelDocumentLoading()
        playbackDisposeBag = DisposeBag()
        processor.stop()
        // Released right away rather than once the stopped state is observed, so that it can't clear Now Playing of the new
        // session afterwards.
        nowPlayingManager.deactivate()

        func cancelDocumentLoading() {
            // Already loaded paragraphs are kept, so that this session can restart without extracting the document again.
            guard !documentLoaded else { return }
            documentLoadingGeneration += 1
            extractionProgress.accept(nil)
            if let speechWorker {
                documentWorkerController.cleanupWorker(speechWorker)
                self.speechWorker = nil
            }
        }
    }
}

// MARK: - SpeechHighlightSessionManagerDelegate

extension SpeechManager: SpeechHighlightSessionManagerDelegate {
    func highlightSessionSegments(forPage pageIndex: Delegate.Index) -> [SpeechDocumentParser.Segment] {
        return segments(forPage: pageIndex)
    }

    func highlightSessionNextReadablePage(after pageIndex: Delegate.Index) -> Delegate.Index? {
        return nextReadablePage(after: pageIndex)
    }

    func highlightSessionPreviousReadablePage(before pageIndex: Delegate.Index) -> Delegate.Index? {
        return previousReadablePage(before: pageIndex)

        /// Returns the previous readable page before `index`, skipping pages without readable content, or nil.
        func previousReadablePage(before index: Delegate.Index) -> Delegate.Index? {
            guard let delegate else { return nil }
            var current = index
            while let previous = delegate.getPreviousPageIndex(from: current) {
                if paragraphIndicesByPage[previous]?.isEmpty == false {
                    return previous
                }
                current = previous
            }
            return nil
        }
    }
}
