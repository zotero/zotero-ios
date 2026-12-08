//
//  ExtensionViewModel.swift
//  ZShare
//
//  Created by Michal Rentka on 25/11/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Combine
import Foundation
import MobileCoreServices
import WebKit
import UniformTypeIdentifiers

import Alamofire
import CocoaLumberjackSwift
import RxSwift

/// `ExtensionViewModel` performs fetching of basic website data, runs the translation server which translates the web data, downloads item data with
/// pdf attachment if available and uploads new item to Zotero.
///
/// These steps are performed for each share:
/// 1. Website data (url, title, cookies and full HTML) are loaded from `NSExtensionItem`,
/// 2. Translation server is run in a hidden WebView (handled by `TranslationWebViewHandler`). It loads item data and attachment if available,
/// 3. If there are multiple items available a picker is shown to the user and after picking an item, translation is finished for that item,
/// 4. If available, pdf attachment is downloaded,
/// 5. The item (with attachment) is stored to DB and necessary API requests are made to submit the item (and prepare for upload),
/// 6. A background upload of the pdf attachment is enqueued,
/// 7. The share extension is closed.
///
/// If there was an upload, it is finished in the main app. The main app marks the attachment item as synced
/// and sends additional request to Zotero API to register the upload.
///
/// Sync is also run in background so that the user can see a current list of collections and pick a Collection where the item should be stored.
final class ExtensionViewModel {
    struct State {
        enum CollectionPickerState {
            case loading, failed
            case picked(Library, Collection?)

            var libraryIsFilesEditable: Bool {
                switch self {
                case .loading, .failed:
                    return false

                case let .picked(library, _):
                    return library.filesEditable
                }
            }
        }

        struct ItemPickerState {
            let items: [(key: String, value: String)]
            var picked: String?
        }

        /// State for loading and processing attachment.
        /// - decoding: Decoding attachment and deciding what to do with it. This is the initial state.
        /// - translating: Translation is in progress. `String` is progress report from javascript code.
        /// - challengePending: Challenge was detected. User must resolve it in web view and continue manually.
        /// - downloading: Translation has ended. The item has an attachment which is being downloaded.
        /// - processed: Processing of attachment has ended (either loading of URL or translation of web). Waiting for submission.
        /// - submitting: Submitting processed attachment to backend.
        /// - done: Sharing was successful, extension should close.
        /// - failed: The attachment decoding, translation process or attachment download failed.
        enum AttachmentState {
            enum Error: Swift.Error {
                case apiFailure
                case cantLoadSchema
                case cantLoadWebData
                case downloadFailed
                case itemsNotFound
                case expired
                case unknown
                case fileMissing
                case downloadedFileNotPdf
                case webViewError(TranslationWebViewHandler.Error)
                case parseError(Parsing.Error)
                case schemaError(SchemaError)
                case quotaLimit(LibraryIdentifier)
                case forbidden(LibraryIdentifier)
                case webDavNotVerified
                case webDavUnauthorized
                case webDavForbidden
                case webDavFailure
                case md5Missing
                case mtimeMissing
                case requiresBrowser
                case snapshotFailed

                var isFatal: Bool {
                    switch self {
                    case .cantLoadWebData,
                         .cantLoadSchema,
                         .forbidden,
                         .itemsNotFound,
                         .parseError,
                         .schemaError,
                         .md5Missing,
                         .mtimeMissing,
                         .requiresBrowser:
                        return true

                    case .apiFailure,
                         .downloadFailed,
                         .expired,
                         .unknown,
                         .fileMissing,
                         .downloadedFileNotPdf,
                         .webViewError,
                         .snapshotFailed,
                         .quotaLimit,
                         .webDavNotVerified,
                         .webDavUnauthorized,
                         .webDavForbidden,
                         .webDavFailure:
                        return false
                    }
                }

                var isFatalOrQuota: Bool {
                    switch self {
                    case .quotaLimit:
                        return true

                    default:
                        return isFatal
                    }
                }
            }

            case decoding
            case translating(String)
            case challengePending
            case downloading(Double)
            case processed
            case failed(Error)

            var error: Error? {
                switch self {
                case .failed(let error):
                    return error

                default:
                    return nil
                }
            }

            var translationInProgress: Bool {
                switch self {
                case .decoding, .translating, .challengePending, .downloading:
                    return true

                default:
                    return false
                }
            }

            var isSubmittable: Bool {
                switch self {
                case .processed: return true

                case .failed(let error):
                    if error.isFatal {
                        return false
                    }

                    switch error {
                    case .apiFailure, .quotaLimit:
                        return false

                    default:
                        return true
                    }

                default: return false
                }
            }
        }

        /// Raw attachment received from NSItemProvider.
        /// - web: Web content received from browser. Web content should be translated. `snapshot` is the page for a webpage snapshot.
        /// - remoteUrl: `URL` instance which is not a local file. This `URL` should be opened in a browser and transformed to `.web(...)` or `.fileUrl(...)`.
        /// - fileUrl: `URL` pointing to a local file.
        /// - remoteFileUrl: `URL` pointing to a remote file.
        /// - string: `String` on which we'll try to run lookup and see if it contains usable identifiers
        enum RawAttachment {
            case web(title: String, url: URL, html: String, snapshot: WebpageSnapshot.Page, cookies: String, frames: [String], userAgent: String, referrer: String)
            case remoteUrl(URL)
            case fileUrl(URL)
            case remoteFileUrl(url: URL, contentType: String, cookies: String, userAgent: String, referrer: String)
        }

        /// Attachment which has been loaded and translated processed/translated.
        /// - item: Translated item which doesn't have an attachment.
        /// - itemWithAttachment: Translated item with attachment data.
        /// - file: `URL` pointing to a local file.
        /// - remoteFile: `URL` pointing to a remote file.
        enum ProcessedAttachment {
            case item(ItemResponse)
            case itemWithAttachment(item: ItemResponse, attachment: [String: Any], attachmentFile: File)
            case file(file: File, filename: String)
        }

        fileprivate struct UploadData {
            enum Kind {
                case file(location: File, collections: Set<String>, tags: [TagResponse])
                case translated(item: ItemResponse, location: File, linkAttachments: [ItemResponse])
            }

            let type: Kind
            let attachment: Attachment
            let file: File
            let filename: String
            let libraryId: LibraryIdentifier
            let userId: Int

            var parentKey: String {
                switch type {
                case .translated(let item, _, _):
                    return item.key

                case .file:
                    return attachment.key
                }
            }

            init(
                item: ItemResponse,
                attachmentTitle: String?,
                attachmentKey: String,
                attachmentData: [String: Any],
                attachmentFile: File,
                linkType: Attachment.FileLinkType,
                linkAttachments: [ItemResponse],
                defaultTitle: String,
                libraryId: LibraryIdentifier,
                userId: Int,
                dateParser: DateParser
            ) {
                let url = attachmentData[FieldKeys.Item.url] as? String
                let filename = FilenameFormatter.filename(from: item, defaultTitle: defaultTitle, ext: attachmentFile.ext, dateParser: dateParser)
                let file = Files.attachmentFile(in: libraryId, key: attachmentKey, filename: filename, contentType: attachmentFile.mimeType)
                let attachment = Attachment(
                    type: .file(filename: filename, contentType: attachmentFile.mimeType, location: .local, linkType: linkType, compressed: false),
                    title: attachmentTitle ?? filename,
                    url: url,
                    key: attachmentKey,
                    libraryId: libraryId
                )

                self.type = .translated(item: item, location: attachmentFile, linkAttachments: linkAttachments)
                self.attachment = attachment
                self.file = file
                self.filename = filename
                self.libraryId = libraryId
                self.userId = userId
            }

            init(file: File, filename: String, attachmentKey: String, linkType: Attachment.FileLinkType, remoteUrl: String?, collections: Set<String>, tags: [TagResponse], libraryId: LibraryIdentifier,
                 userId: Int) {
                let newFile = Files.attachmentFile(in: libraryId, key: attachmentKey, filename: filename, contentType: file.mimeType)
                let attachment = Attachment(
                    type: .file(filename: filename, contentType: file.mimeType, location: .local, linkType: linkType, compressed: false),
                    title: filename,
                    url: remoteUrl,
                    key: attachmentKey,
                    libraryId: libraryId
                )

                self.type = .file(location: file, collections: collections, tags: tags)
                self.attachment = attachment
                self.file = newFile
                self.filename = filename
                self.libraryId = libraryId
                self.userId = userId
            }
        }

        // Newly generated key for attachment (used to store attachment file at correct location)
        let attachmentKey: String
        // Title of website where share extension is visible
        var title: String?
        // URL of website where share extension is visible
        var url: String?
        // Selected collection in collection picker
        var selectedCollectionId: CollectionIdentifier
        // Library id of selected collection in collection picker
        var selectedLibraryId: LibraryIdentifier
        // State of collection picker
        var collectionPickerState: CollectionPickerState
        // Recently picked collections in collection picker
        var recents: [RecentData]
        // Item picker state
        var itemPickerState: ItemPickerState?
        // State of attachment
        var attachmentState: AttachmentState
        // Item that was decoded and is expected to be saved by share extension (shown in UI)
        var expectedItem: ItemResponse?
        // Attachment that was decoded and is expected to be saved by share extension (shown in UI)
        var expectedAttachment: (String, File)?
        // Actually processed item/attachment/both which were successfully decoded, downloaded and are ready for submission.
        var processedAttachment: ProcessedAttachment?
        // Tags decoded with item
        var tags: [Tag]
        // Link attachments (translator attachments with `snapshot: false` or `linkMode: "linked_url"`) decoded with item. These are always saved as `linked_url` attachments.
        var linkAttachments: [[String: Any]]
        // `true` when share extension is submitting item/attachment/both, `false` otherwise
        var isSubmitting: Bool
        // `true` when share extension should close
        var isDone: Bool
        // Count of retries on download failure
        var retryCount: Int

        init() {
            self.attachmentKey = KeyGenerator.newKey
            self.selectedCollectionId = Defaults.shared.selectedCollectionId
            self.selectedLibraryId = Defaults.shared.selectedLibraryId
            self.collectionPickerState = .loading
            self.attachmentState = .decoding
            self.recents = []
            self.tags = []
            self.linkAttachments = []
            self.isSubmitting = false
            self.isDone = false
            self.retryCount = 0
        }
    }

    @Published var state: State
    // Optional handler to deal with webs that provide PDFs through redirection
    private var redirectHandler: RedirectWebViewHandler?
    private var challengePendingOriginalURL: URL?
    private weak var webView: WKWebView?
    // Provides the hidden web view in which webpage snapshots are captured.
    weak var webViewProvider: WebViewProvider?
    // Shared webpage, kept for a snapshot until translation finishes. `nil` if the shared content isn't a webpage.
    private var snapshotSource: SnapshotSource?
    private var snapshotHandler: SnapshotWebViewHandler?
    private var snapshotTask: Task<Void, Never>?

    private static let defaultLibraryId: LibraryIdentifier = .custom(.myLibrary)
    private static let defaultExtension = "pdf"
    private static let defaultMimetype = "application/pdf"
    private static let zipMimetype = "application/zip"

    private let syncController: SyncController
    private let apiClient: ApiClient
    private let attachmentDownloader: AttachmentDownloader
    private let dbStorage: DbStorage
    private let fileStorage: FileStorage
    private let schemaController: SchemaController
    private let webDavController: WebDavController
    private let dateParser: DateParser
    private let translationHandler: TranslationWebViewHandler
    private let backgroundUploader: BackgroundUploader
    private let backgroundUploadObserver: BackgroundUploadObserver
    private let backgroundQueue: DispatchQueue
    private let backgroundScheduler: SerialDispatchQueueScheduler
    private let recognizerController: RecognizerController
    private let disposeBag: DisposeBag
    // Custom `URLSession` has to be used for downloading, instead of existing `apiClient`, so that we can include original cookies in download requests.
    private let downloadUrlSession: URLSession

    private struct SnapshotSource {
        let url: URL
        let html: String
        let viewportSize: CGSize?
        let cookies: String
        let userAgent: String
        let referrer: String
    }

    private struct SubmissionData {
        let filesize: UInt64
        let md5: String
        let mtime: Int
    }

    init(
        webView: WKWebView,
        apiClient: ApiClient,
        attachmentDownloader: AttachmentDownloader,
        backgroundUploader: BackgroundUploader,
        backgroundUploadObserver: BackgroundUploadObserver,
        dbStorage: DbStorage,
        schemaController: SchemaController,
        webDavController: WebDavController,
        dateParser: DateParser,
        fileStorage: FileStorage,
        syncController: SyncController,
        translatorsController: TranslatorsAndStylesController,
        recognizerController: RecognizerController
    ) {
        let queue = DispatchQueue(label: "org.zotero.ZShare.BackgroundQueue", qos: .userInteractive)

        let storage = HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier: AppGroup.identifier)
        storage.cookieAcceptPolicy = .always

        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = storage
        configuration.httpShouldSetCookies = true
        configuration.httpCookieAcceptPolicy = .always

        let sessionOperationQueue = OperationQueue()
        sessionOperationQueue.underlyingQueue = queue

        self.downloadUrlSession = URLSession(configuration: configuration, delegate: nil, delegateQueue: sessionOperationQueue)
        self.webView = webView
        self.syncController = syncController
        self.apiClient = apiClient
        self.attachmentDownloader = attachmentDownloader
        self.backgroundUploader = backgroundUploader
        self.backgroundUploadObserver = backgroundUploadObserver
        self.dbStorage = dbStorage
        self.fileStorage = fileStorage
        self.schemaController = schemaController
        self.webDavController = webDavController
        self.dateParser = dateParser
        self.translationHandler = TranslationWebViewHandler(webView: webView, translatorsController: translatorsController)
        self.backgroundQueue = queue
        self.backgroundScheduler = SerialDispatchQueueScheduler(queue: queue, internalSerialQueueName: "org.zotero.ZShare.BackgroundScheduler")
        self.recognizerController = recognizerController
        self.state = State()
        self.disposeBag = DisposeBag()

        self.setupSyncObserving()
        self.setupWebHandlerObserving()
    }

    deinit {
        DDLogInfo("ExtensionViewModel: deinitialize")
    }

    // MARK: - Actions

    func start(with extensionItem: NSExtensionItem) {
        challengePendingOriginalURL = nil
        // Start sync in background, so that collections are available for user to pick
        DDLogInfo("ExtensionViewModel: start sync")
        self.syncController.start(type: .collectionsOnly, libraries: .all, retryAttempt: 0)
        DDLogInfo("ExtensionViewModel: load extension item")
        self.loadAttachment(from: extensionItem)
            // An app may never deliver what it shared. Loading takes a moment otherwise, as the data is already there.
            .timeout(.seconds(20), scheduler: MainScheduler.instance)
            // `NSItemProvider` calls back on a background thread, but processing drives `WKWebView`, which WebKit only allows on the main thread.
            .observe(on: MainScheduler.instance)
            .subscribe(onSuccess: { [weak self] attachment in
                self?.process(attachment: attachment)
            }, onFailure: { [weak self] error in
                guard let self = self else { return }
                DDLogError("ExtensionViewModel: could not load attachment - \(error)")
                self.state.attachmentState = .failed(self.attachmentError(from: error, libraryId: nil))
            })
            .disposed(by: self.disposeBag)
    }

    func cancel() {
        challengePendingOriginalURL = nil
        snapshotTask?.cancel()
        snapshotTask = nil
        if let snapshotHandler {
            Task { @MainActor in snapshotHandler.tearDown() }
        }
        snapshotHandler = nil
        guard let attachment = self.state.processedAttachment else { return }
        switch attachment {
        case .itemWithAttachment(_, _, let file), .file(let file, _):
            // Remove temporary local file if it exists
            try? self.fileStorage.remove(file)

        case .item: break
        }
    }

    // MARK: - Processing attachments

    private func loadAttachment(from extensionItem: NSExtensionItem) -> Single<State.RawAttachment> {
        let observables = (extensionItem.attachments ?? [])
            .sorted(by: { lAttachment, rAttachment in
                // propertyList > url > plainText/others
                if lAttachment.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
                    return true
                }
                if rAttachment.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
                    return false
                }
                if lAttachment.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    return true
                }
                if rAttachment.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    return false
                }
                return true
            })
            .map({ self.loadProviderData(from: $0) })
        return Observable.concat(observables)
            .filter({ value in
                switch value {
                case .success:
                    return true

                case .failure:
                    return false
                }
            })
            .first()
            .flatMap { value in
                guard let value else {
                    return Single.error(State.AttachmentState.Error.cantLoadWebData)
                }

                switch value {
                case .success(let attachment):
                    return Single.just(attachment)

                case .failure(let error):
                    return Single.error(error)
                }
            }
    }

    private func loadProviderData(from itemProvider: NSItemProvider) -> Observable<Result<State.RawAttachment, State.AttachmentState.Error>> {
        if itemProvider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
            DDLogInfo("ExtensionViewModel: item provider for property list")
            return self.loadWebData(from: itemProvider)
        } else if itemProvider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            DDLogInfo("ExtensionViewModel: item provider for URL")
            return self.loadUrl(from: itemProvider)
        } else if itemProvider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            DDLogInfo("ExtensionViewModel: item provider for plain text")
            return self.loadPlainText(from: itemProvider)
        }

        return Observable.just(.failure(.cantLoadWebData))
    }

    private func process(attachment: State.RawAttachment) {
        switch attachment {
        case .web(let title, let url, let html, let snapshot, let cookies, let frames, let userAgent, let referrer):
            processWeb(title: title, url: url, html: html, snapshot: snapshot, cookies: cookies, frames: frames, userAgent: userAgent, referrer: referrer)

        case .remoteUrl(let url):
            self.process(remoteUrl: url)

        case .fileUrl(let url):
            self.process(fileUrl: url)

        case .remoteFileUrl(let url, let contentType, let cookies, let userAgent, let referrer):
            self.process(remoteFileUrl: url, contentType: contentType, cookies: cookies, userAgent: userAgent, referrer: referrer)
        }
    }

    private func processWeb(title: String, url: URL, html: String, snapshot: WebpageSnapshot.Page, cookies: String, frames: [String], userAgent: String, referrer: String) {
        var state = self.state
        state.title = title
        state.url = url.absoluteString
        self.state = state

        DDLogInfo("ExtensionViewModel: start translation")

        snapshotSource = SnapshotSource(url: url, html: snapshot.html ?? html, viewportSize: snapshot.viewportSize, cookies: cookies, userAgent: userAgent, referrer: referrer)
        self.translationHandler.translate(url: url, title: title, html: html, cookies: cookies, frames: frames, userAgent: userAgent, referrer: referrer)
    }

    private func process(remoteUrl url: URL) {
        DDLogInfo("ExtensionViewModel: load web")

        self.translationHandler.loadWebData(from: url)
                               .subscribe(onSuccess: { [weak self] attachment in
                                   self?.process(attachment: attachment)
                               }, onFailure: { [weak self] error in
                                   guard let self = self else { return }
                                   DDLogError("ExtensionViewModel: webview could not load data - \(error)")
                                   self.state.attachmentState = .failed(self.attachmentError(from: error, libraryId: nil))
                               })
                               .disposed(by: self.disposeBag)
    }

    private func process(fileUrl url: URL, expectedAttachmentFilename: String? = nil) {
        let filename = url.lastPathComponent
        let expectedAttachmentFilename = expectedAttachmentFilename ?? filename
        let tmpFile = Files.temporaryFile(ext: url.pathExtension)

        copyFile(from: url.path, to: tmpFile)
            .subscribe(onSuccess: { [weak self] _ in
                guard let self else { return }
                guard FeatureGates.enabled.contains(.documentWorker), fileStorage.isPdf(file: tmpFile), let file = tmpFile as? FileData else {
                    updateState(with: .processed)
                    return
                }
                recognize(file: file)
            }, onFailure: { [weak self] _ in
                self?.state.attachmentState = .failed(.fileMissing)
            })
            .disposed(by: disposeBag)

        func updateState(with attachmentState: State.AttachmentState) {
            var state = self.state
            state.processedAttachment = .file(file: tmpFile, filename: expectedAttachmentFilename)
            state.expectedAttachment = (expectedAttachmentFilename, tmpFile)
            state.attachmentState = attachmentState
            self.state = state
        }

        func recognize(file: FileData) {
            recognizerController.queue(task: .init(file: file, kind: .simple))
                .subscribe { [weak self] update in
                    guard let self else { return }
                    switch update.kind {
                    case .failed(let error):
                        DDLogError("ExtensionViewModel: could not recognize shared file - \(error)")
                        updateState(with: .processed)

                    case .cancelled:
                        updateState(with: .processed)

                    case .inProgress:
                        updateState(with: .decoding)

                    case .translated(let item):
                        var state = self.state
                        state.expectedItem = item
                        state.expectedAttachment = ("PDF", tmpFile)
                        state.attachmentState = .processed
                        // attachment is only used to get an optional URL, so we can safely pass an empty dictionary
                        state.processedAttachment = .itemWithAttachment(item: item, attachment: [:], attachmentFile: file)
                        self.state = state

                    case .enqueued, .createdParent:
                        break
                    }
                }
                .disposed(by: disposeBag)
        }
    }

    private func process(remoteFileUrl url: URL, contentType: String, cookies: String, userAgent: String, referrer: String) {
        let filename = url.lastPathComponent
        let file = Files.shareExtensionDownload(key: self.state.attachmentKey, contentType: contentType)

        var state = self.state
        state.url = url.absoluteString
        state.title = url.absoluteString
        state.attachmentState = .downloading(0)
        state.expectedAttachment = (filename, file)
        self.state = state

        DDLogInfo("ExtensionViewModel: download file")
        self.download(url: url, to: file, cookies: cookies, userAgent: userAgent, referrer: referrer)
            .observe(on: MainScheduler.instance)
            .subscribe(onSuccess: { [weak self] _ in
                guard let self = self else { return }

                if self.fileStorage.isPdf(file: file) {
                    DDLogInfo("ExtensionViewModel: downloaded pdf")
                    process(fileUrl: file.createUrl(), expectedAttachmentFilename: filename)
                } else {
                    DDLogInfo("ExtensionViewModel: downloaded unsupported file")
                    var state = self.state
                    state.processedAttachment = nil
                    state.attachmentState = .failed(.downloadedFileNotPdf)
                    state.expectedAttachment = nil
                    // Remove downloaded file, it won't be used anymore
                    try? self.fileStorage.remove(file)
                    self.state = state
                }
            }, onFailure: { [weak self] error in
                DDLogError("ExtensionViewModel: could not download shared file - \(url.absoluteString) - \(error)")
                self?.state.attachmentState = .failed(.downloadFailed)
                try? self?.fileStorage.remove(file)
            })
            .disposed(by: self.disposeBag)
    }

    private func loadUrl(from itemProvider: NSItemProvider) -> Observable<Result<State.RawAttachment, State.AttachmentState.Error>> {
        return Observable.create { [weak itemProvider] subscriber in
            guard let itemProvider = itemProvider else {
                subscriber.on(.next(.failure(.cantLoadWebData)))
                subscriber.on(.completed)
                return Disposables.create()
            }

            DDLogInfo("ExtensionViewModel: load item provider")

            itemProvider.loadItem(forTypeIdentifier: (UTType.url.identifier), options: nil, completionHandler: { item, error in
                DDLogInfo("ExtensionViewModel: loaded item provider")
                if let error = error {
                    DDLogError("ExtensionViewModel: url load error - \(error)")
                }

                if let url = item as? URL {
                    DDLogInfo("ExtensionViewModel: loaded url")
                    let attachment = url.isFileURL ? State.RawAttachment.fileUrl(url) : State.RawAttachment.remoteUrl(url)
                    subscriber.on(.next(.success(attachment)))
                } else {
                    DDLogError("ExtensionViewModel: can't load URL")
                    subscriber.on(.next(.failure(.cantLoadWebData)))
                }

                subscriber.on(.completed)
            })

            return Disposables.create()
        }
    }

    /// Creates an Observable for NSExtensionItem to load web data.
    /// - parameter extensionItem: `NSExtensionItem` passed from `NSExtensionContext` from share extension view controller.
    /// - returns: Observable for loading: title, url, full HTML, cookies, iframes content.
    private func loadWebData(from itemProvider: NSItemProvider) -> Observable<Result<State.RawAttachment, State.AttachmentState.Error>> {
        return Observable.create { [weak itemProvider] subscriber in
            guard let itemProvider = itemProvider else {
                subscriber.on(.next(.failure(.cantLoadWebData)))
                subscriber.on(.completed)
                return Disposables.create()
            }

            DDLogInfo("ExtensionViewModel: load item provider")

            itemProvider.loadItem(forTypeIdentifier: (UTType.propertyList.identifier), options: nil, completionHandler: { item, error in
                DDLogInfo("ExtensionViewModel: loaded item provider")
                if let error = error {
                    DDLogError("ExtensionViewModel: web data load error - \(error)")
                }

                guard let scriptData = item as? [String: Any],
                      let data = scriptData[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any],
                      data["hasDocument"] as? Bool == true,
                      let url = (data["url"] as? String).flatMap(URL.init),
                      let cookies = data["cookies"] as? String,
                      let userAgent = data["userAgent"] as? String,
                      let referrer = data["referrer"] as? String
                else {
                    DDLogError("ExtensionViewModel: can't read script data")
                    subscriber.on(.next(.failure(.cantLoadWebData)))
                    subscriber.on(.completed)
                    return
                }

                if let contentType = data["contentType"] as? String, !contentType.hasPrefix("text/html"), !contentType.hasPrefix("application/xhtml") {
                    DDLogInfo("ExtensionViewModel: loaded remote file")
                    subscriber.on(.next(.success(.remoteFileUrl(url: url, contentType: contentType, cookies: cookies, userAgent: userAgent, referrer: referrer))))
                } else if let title = data["title"] as? String,
                          let html = data["html"] as? String,
                          let frames = data["frames"] as? [String] {
                    DDLogInfo("ExtensionViewModel: loaded web")
                    let snapshot = WebpageSnapshot.Page(scriptData: data)
                    subscriber.on(.next(.success(.web(title: title, url: url, html: html, snapshot: snapshot, cookies: cookies, frames: frames, userAgent: userAgent, referrer: referrer))))
                } else {
                    DDLogError("ExtensionViewModel: script data don't contain required info")
                    DDLogError("\(data)")
                    subscriber.on(.next(.failure(.cantLoadWebData)))
                }

                subscriber.on(.completed)
            })

            return Disposables.create()
        }
    }

    private func loadPlainText(from itemProvider: NSItemProvider) -> Observable<Result<State.RawAttachment, State.AttachmentState.Error>> {
        return Observable.create { [weak itemProvider] subscriber in
            guard let itemProvider = itemProvider else {
                subscriber.on(.next(.failure(.cantLoadWebData)))
                subscriber.on(.completed)
                return Disposables.create()
            }

            DDLogInfo("ExtensionViewModel: load item provider")

            itemProvider.loadItem(forTypeIdentifier: (UTType.plainText.identifier), options: nil, completionHandler: { item, error in
                DDLogInfo("ExtensionViewModel: loaded item provider")
                if let error = error {
                    DDLogError("ExtensionViewModel: url plaintext error - \(error)")
                }

                if let string = item as? String {
                    DDLogInfo("ExtensionViewModel: loaded plaintext")

                    if let url = URL(string: string), !url.isFileURL {
                        DDLogInfo("ExtensionViewModel: plaintext was url - \(string)")
                        subscriber.on(.next(.success(.remoteUrl(url))))
                    } else {
                        DDLogInfo("ExtensionViewModel: plaintext not url - \(string)")
                        subscriber.on(.next(.failure(.cantLoadWebData)))
                    }
                } else {
                    DDLogError("ExtensionViewModel: can't load plaintext")
                    subscriber.on(.next(.failure(.cantLoadWebData)))
                }

                subscriber.on(.completed)
            })

            return Disposables.create()
        }
    }

    // MARK: - Translation

    /// Observes `WebViewHandler` translation process and acts accordingly.
    private func setupWebHandlerObserving() {
        self.translationHandler.observable
                               .observe(on: MainScheduler.instance)
                               .subscribe(onNext: { [weak self] action in
                                   if case .challengePending = self?.state.attachmentState {
                                       DDLogWarn("ExtensionViewModel: received webview action while challenge is pending - \(action)")
                                       return
                                   }
                                   switch action {
                                   case .loadedItems(let data, let cookies, let userAgent, let referrer):
                                       DDLogInfo("ExtensionViewModel: webview action - loaded \(data.count) zotero items")
                                       self?.processItems(data, cookies: cookies, userAgent: userAgent, referrer: referrer)

                                   case .selectItem(let data):
                                       DDLogInfo("ExtensionViewModel: webview action - loaded \(data.count) list items")
                                       self?.state.itemPickerState = State.ItemPickerState(items: data, picked: nil)

                                   case .reportProgress(let progress):
                                       DDLogInfo("ExtensionViewModel: webview action - progress \(progress)")
                                       self?.state.attachmentState = .translating(progress)

                                   case .challengeDetected(let challengeURL):
                                       DDLogInfo("ExtensionViewModel: webview action - challenge detected \(challengeURL?.absoluteString ?? "-")")
                                       self?.handleChallenge(challengeURL)
                                   }
                               }, onError: { [weak self] error in
                                   guard let self = self else { return }
                                   DDLogError("ExtensionViewModel: web view error - \(error)")
                                   let attachmentState: State.AttachmentState = .failed(attachmentError(from: error, libraryId: nil))
                                   if case .noSuccessfulTranslators = error as? TranslationWebViewHandler.Error, let url = state.url, canSaveSnapshot(itemCount: 1) {
                                       // No translator found metadata, so the page is saved as a webpage item. Attach a snapshot to it, like the Zotero Connector.
                                       captureSnapshot(
                                           for: webpageItem(url: url, libraryId: Self.defaultLibraryId, collectionKeys: [], tags: []),
                                           attachmentTitle: L10n.Shareext.snapshotTitle,
                                           stateOnFailure: attachmentState
                                       )
                                       return
                                   }
                                   state.attachmentState = attachmentState
                               })
                               .disposed(by: self.disposeBag)
    }

    func continueAfterChallenge() {
        guard let originalURL = challengePendingOriginalURL else { return }
        DDLogInfo("ExtensionViewModel: continue after challenge")
        challengePendingOriginalURL = nil
        state.attachmentState = .decoding
        // Replace the challenge page with a blank one, which also cancels its pending loads. Stopping them isn't enough: the challenge page's scripts
        // keep running, and a navigation they start (e.g. Cloudflare's redirect after verification) would cancel loading the original page (-999)
        // if it happened before that page commits. The blank page commits before `load(webUrl:)` starts loading, as that load is delayed.
        webView?.loadHTMLString("", baseURL: nil)
        webView?.isHidden = true
        process(remoteUrl: originalURL)
    }

    private func handleChallenge(_ challengeURL: URL?) {
        guard let originalURL = state.url.flatMap(URL.init(string:)) ?? challengeURL  else {
            state.attachmentState = .failed(.requiresBrowser)
            return
        }
        challengePendingOriginalURL = originalURL
        state.url = originalURL.absoluteString
        state.attachmentState = .challengePending
        webView?.isHidden = false
        webView?.load(URLRequest(url: originalURL))
    }

    /// Parses item from translation response, starts attachment download if available.
    private func processItems(_ data: [[String: Any]], cookies: String?, userAgent: String?, referrer: String?) {
        let item: ItemResponse
        let attachment: [String: Any]?
        let snapshotAttachment: [String: Any]?

        do {
            DDLogInfo("ExtensionViewModel: parse zotero items")
            let (_item, _attachment, _snapshotAttachment, linkAttachments) = try parse(data, schemaController: schemaController)
            item = _item
            attachment = _attachment
            snapshotAttachment = _snapshotAttachment
            if !linkAttachments.isEmpty {
                DDLogInfo("ExtensionViewModel: parsed \(linkAttachments.count) link attachment(s)")
            }
            self.state.linkAttachments = linkAttachments
        } catch let error {
            DDLogError("ExtensionViewModel: could not process item - \(error)")
            self.state.attachmentState = .failed(self.attachmentError(from: error, libraryId: nil))
            return
        }

        guard let attachment = attachment, let urlString = attachment["url"] as? String, let url = URL(string: urlString) else {
            if let snapshotAttachment, canSaveSnapshot(itemCount: data.count) {
                DDLogInfo("ExtensionViewModel: parsed item with snapshot attachment")
                captureSnapshot(for: item, attachmentTitle: WebpageSnapshot.attachmentTitle(from: snapshotAttachment), stateOnFailure: .processed)
                return
            }
            DDLogInfo("ExtensionViewModel: parsed item without attachment")
            var state = self.state
            state.processedAttachment = .item(item)
            state.expectedItem = item
            state.attachmentState = .processed
            self.state = state
            return
        }

        DDLogInfo("ExtensionViewModel: parsed item with attachment, download attachment")

        let file = Files.shareExtensionDownload(key: self.state.attachmentKey, ext: ExtensionViewModel.defaultExtension)
        self.download(item: item, attachment: attachment, attachmentUrl: url, to: file, cookies: cookies, userAgent: userAgent, referrer: referrer)
    }

    private func download(item: ItemResponse, attachment: [String: Any], attachmentUrl url: URL, to file: File, cookies: String?, userAgent: String?, referrer: String?) {
        let attachmentTitle = ((attachment["title"] as? String) ?? self.state.title) ?? ""

        var state = self.state
        state.attachmentState = .downloading(0)
        state.expectedItem = item
        state.expectedAttachment = (attachmentTitle, file)
        state.processedAttachment = .item(item)
        self.state = state

        addCloudflareCookie(host: url.host(percentEncoded: false) ?? "", existingCookies: cookies, userAgent: userAgent) { [weak self] cookies, userAgent in
            guard let self else { return }
            download(url: url, to: file, cookies: cookies, userAgent: userAgent, referrer: referrer)
                .observe(on: MainScheduler.instance)
                .subscribe(onSuccess: { [weak self] _ in
                    self?.processDownload(of: attachment, url: url, file: file, item: item, cookies: cookies, userAgent: userAgent, referrer: referrer)
                }, onFailure: { [weak self] error in
                    DDLogError("ExtensionViewModel: could not download translated file - \(url.absoluteString) - \(error)")
                    self?.state.attachmentState = .failed(.downloadFailed)
                })
                .disposed(by: disposeBag)
        }

        /// Adds Cloudflare clearance cookies from the web view. Cloudflare only accepts them together with the User-Agent that obtained them,
        /// so the web view's User-Agent replaces the given one when they're added.
        func addCloudflareCookie(host: String, existingCookies: String?, userAgent: String?, completion: @escaping (String?, String?) -> Void) {
            guard let webView else { return completion(existingCookies, userAgent) }
            let webViewUserAgent = webView.customUserAgent
            let store = webView.configuration.websiteDataStore.httpCookieStore
            store.getCloudflareCookies(host: host) { cloudflareCookies in
                guard !cloudflareCookies.isEmpty else { return completion(existingCookies, userAgent) }
                var cookieString = cloudflareCookies.map({ "\($0.name)=\($0.value)" }).joined(separator: "; ")
                if let existingCookies, !existingCookies.isEmpty {
                    cookieString = existingCookies + "; " + cookieString
                }
                let clearanceUserAgent = webViewUserAgent.flatMap({ $0.isEmpty ? nil : $0 }) ?? userAgent
                completion(cookieString, clearanceUserAgent)
            }
        }
    }

    private func processDownload(of attachment: [String: Any], url: URL, file: File, item: ItemResponse, cookies: String?, userAgent: String?, referrer: String?) {
        if fileStorage.isPdf(file: file) {
            DDLogInfo("ExtensionViewModel: downloaded pdf")
            var state = self.state
            state.attachmentState = .processed
            state.processedAttachment = .itemWithAttachment(item: item, attachment: attachment, attachmentFile: file)
            self.state = state
            return
        }

        DDLogInfo("ExtensionViewModel: downloaded unsupported attachment")

        // Remove downloaded file, it won't be used anymore
        try? fileStorage.remove(file)

        guard (url.host ?? "").contains("sciencedirect") else {
            state.attachmentState = .failed(.downloadedFileNotPdf)
            return
        }

        // Try loading the url in webview to bypass redirects

        DDLogInfo("ExtensionViewModel: detected sciencedirect, trying redirect")

        state.attachmentState = .downloading(0)
        state.retryCount += 1

        getRedirectedPdfUrl(from: url) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let result):
                if result.url != url && state.retryCount < 3 {
                    download(item: item, attachment: attachment, attachmentUrl: result.url, to: file, cookies: result.cookies, userAgent: result.userAgent, referrer: result.referrer)
                    webView?.isHidden = true
                    webView?.stopLoading()
                    return
                }

            case .failure(let error):
                switch error {
                case .timeout(let url):
                    if url?.host()?.lowercased() == "challenges.cloudflare.com" {
                        webView?.isHidden = false
                        return
                    }
                    // Check if there is a captcha, in order to show the web view.
                    let captchaLocator = ".challenge-form"
                    let javascript = "document.querySelector('\(captchaLocator)') !== null"
                    webView?.call(javascript: javascript)
                        .observe(on: MainScheduler.instance)
                        .subscribe(onSuccess: { [weak self] result in
                            guard let self else { return }
                            if let result = result as? Bool, result == true {
                                webView?.isHidden = false
                            } else {
                                state.attachmentState = .failed(.downloadedFileNotPdf)
                            }
                        }, onFailure: { [weak self] _ in
                            guard let self else { return }
                            webView?.stopLoading()
                            state.attachmentState = .failed(.downloadedFileNotPdf)
                        })
                        .disposed(by: disposeBag)
                    return

                default:
                    break
                }
            }
            webView?.isHidden = true
            webView?.stopLoading()
            state.attachmentState = .failed(.downloadedFileNotPdf)
        }

        func getRedirectedPdfUrl(from url: URL, completion: @escaping RedirectWebViewCompletion) {
            guard let webView else {
                completion(.failure(.webViewNil))
                return
            }

            let handler = RedirectWebViewHandler(url: url, timeoutPerRedirect: .seconds(2), webView: webView)
            handler.getPdfUrl(completion: completion)
            redirectHandler = handler
        }
    }

    /// Tries to parse `ItemResponse` from data returned by translation server. It prioritizes items with attachments if there are multiple items.
    /// - parameter data: Data to parse
    /// - parameter schemaController: SchemaController which is used for validating item type and field types
    /// - returns: `ItemResponse` of parsed item, optional PDF attachment dictionary with title and url, optional attachment dictionary with which the translator
    ///            asks for a snapshot of the page and link attachment dictionaries.
    private func parse(_ data: [[String: Any]], schemaController: SchemaController) throws -> (ItemResponse, [String: Any]?, [String: Any]?, [[String: Any]]) {
        // Prefer the first item with a PDF attachment (if available)
        guard let itemData = data.first(where: { pdfAttachment(in: $0) != nil }) ?? data.first else {
            throw State.AttachmentState.Error.itemsNotFound
        }

        var item = try ItemResponse(translatorResponse: itemData, schemaController: self.schemaController)
        if !item.tags.isEmpty {
            item = item.copyWithAutomaticTags
        }
        let attachments = (itemData["attachments"] as? [[String: Any]]) ?? []
        var attachment: [String: Any]?
        if Defaults.shared.shareExtensionIncludeAttachment {
            attachment = pdfAttachment(in: itemData)
        }
        let snapshotAttachment = WebpageSnapshot.requestedAttachment(in: attachments)
        // Link attachments are always saved, regardless of the attachment download setting.
        let linkAttachments = attachments.filter({ ItemResponse.isTranslatorLinkAttachment($0) })

        return (item, attachment, snapshotAttachment, linkAttachments)

        func pdfAttachment(in itemData: [String: Any]) -> [String: Any]? {
            return (itemData["attachments"] as? [[String: Any]])?.first(where: { !ItemResponse.isTranslatorLinkAttachment($0) && ($0["mimeType"] as? String) == ExtensionViewModel.defaultMimetype })
        }
    }

    // MARK: - Snapshot

    /// Whether a snapshot of the shared webpage should be saved with the item (see `WebpageSnapshot.shouldSave`).
    private func canSaveSnapshot(itemCount: Int) -> Bool {
        guard snapshotSource != nil, webViewProvider != nil else { return false }
        return WebpageSnapshot.shouldSave(isEnabled: Defaults.shared.shareExtensionSaveSnapshot, itemCount: itemCount, isPickedFromList: state.itemPickerState != nil)
    }

    /// Captures a snapshot of the shared webpage and attaches it to `item`. If the capture fails, the item can still be saved without it.
    /// - parameter item: Item to attach the snapshot to.
    /// - parameter attachmentTitle: Title of the snapshot attachment.
    /// - parameter stateOnFailure: Attachment state to use if the capture fails. With `.processed` the item is saved without a snapshot.
    private func captureSnapshot(for item: ItemResponse, attachmentTitle: String, stateOnFailure: State.AttachmentState) {
        guard let source = snapshotSource, let webViewProvider else { return }
        let file = Files.shareExtensionDownload(key: state.attachmentKey, ext: WebpageSnapshot.fileExtension)

        var state = self.state
        // Shown like a download: activity in the attachment row and saving disabled until the capture finishes.
        state.attachmentState = .downloading(0)
        state.expectedItem = item
        state.expectedAttachment = (attachmentTitle, file)
        state.processedAttachment = .item(item)
        self.state = state

        DDLogInfo("ExtensionViewModel: capture snapshot")
        let fileStorage = self.fileStorage
        snapshotTask = Task { @MainActor [weak self] in
            let handler = SnapshotWebViewHandler(webViewProvider: webViewProvider, viewportSize: source.viewportSize, cookies: source.cookies, userAgent: source.userAgent, referrer: source.referrer)
            self?.snapshotHandler = handler
            let start = Date()
            var savedFile: File?
            do {
                let result = try await handler.capture(html: source.html, url: source.url)
                try Task.checkCancellation()
                try fileStorage.write(Data(result.html.utf8), to: file, options: .atomic)
                savedFile = file
                let duration = String(format: "%.1f", Date().timeIntervalSince(start))
                DDLogInfo("ExtensionViewModel: captured snapshot in \(duration) s - \(result.html.utf8.count) bytes, \(result.requests) requests (\(result.failedRequests) failed), laid out \(result.layoutWidth) px wide")
            } catch {
                DDLogError("ExtensionViewModel: could not capture snapshot - \(error)")
            }
            handler.tearDown()

            guard let self, !Task.isCancelled else { return }
            snapshotHandler = nil
            snapshotTask = nil

            var state = self.state
            if let savedFile {
                let attachment: [String: Any] = ["title": attachmentTitle, "url": source.url.absoluteString, "mimeType": WebpageSnapshot.mimeType]
                state.processedAttachment = .itemWithAttachment(item: item, attachment: attachment, attachmentFile: savedFile)
                state.attachmentState = .processed
            } else if case .processed = stateOnFailure {
                // The item can still be saved, without the snapshot.
                state.expectedAttachment = nil
                state.attachmentState = .failed(.snapshotFailed)
            } else {
                state.expectedItem = nil
                state.expectedAttachment = nil
                state.processedAttachment = nil
                if case .failed(.webViewError(.noSuccessfulTranslators)) = stateOnFailure {
                    // The page can still be saved as a webpage item, without the snapshot. Say why there's none.
                    state.attachmentState = .failed(.snapshotFailed)
                } else {
                    state.attachmentState = stateOnFailure
                }
            }
            self.state = state
        }
    }

    /// Sets picked item if multiple items were found.
    func pickItem(_ data: (String, String)) {
        self.state.itemPickerState?.picked = data.1
        self.translationHandler.selectItem(data)
    }

    // MARK: - Attachment Download

    /// Starts download of PDF attachment. Downloads it to temporary folder.
    /// - parameter url: URL of file to download.
    /// - parameter file: File path where the file should be stored.
    /// - parameter cookies: Cookies to include in the request.
    private func download(url: URL, to file: File, cookies: String?, userAgent: String?, referrer: String?) -> Single<()> {
        return Single.create { [weak self] subscriber in
            guard let self = self else {
                subscriber(.failure(State.AttachmentState.Error.expired))
                return Disposables.create()
            }

            do {
                var request = try URLRequest(url: url, method: .get)
                if let value = userAgent {
                    request.setValue(value, forHTTPHeaderField: "User-Agent")
                }
                if let value = referrer {
                    request.setValue(value, forHTTPHeaderField: "Referer")
                }

                self.downloadUrlSession.set(cookies: cookies, domain: url.host ?? "")

                let task = self.downloadUrlSession.downloadTask(with: request) { [weak self] location, _, error in
                    guard let self = self else {
                        subscriber(.failure(State.AttachmentState.Error.expired))
                        return
                    }

                    guard let location = location else {
                        DDLogError("ExtensionViewModel: could not download \(url.absoluteString) - \(String(describing: error))")
                        subscriber(.failure(error ?? State.AttachmentState.Error.unknown))
                        return
                    }

                    do {
                        try self.fileStorage.move(from: location.path, to: file)
                    } catch let error {
                        DDLogError("ExtensionViewModel: can't move downloaded file - \(error)")
                        subscriber(.failure(error))
                        return
                    }

                    subscriber(.success(()))
                }

                self.observe(downloadProgress: task.progress)

                task.resume()
            } catch let error {
                subscriber(.failure(error))
            }

            return Disposables.create()
        }
    }

    private func observe(downloadProgress: Progress) {
        downloadProgress.observable
                       .observe(on: MainScheduler.instance)
                       .subscribe(onNext: { [weak self] progress in
                           guard let self = self else { return }
                           switch self.state.attachmentState {
                           case .downloading:
                               self.state.attachmentState = .downloading(progress.fractionCompleted)

                           default: break
                           }
                       })
                       .disposed(by: self.disposeBag)
    }

    // MARK: - Submission

    /// Submits translated item (and attachment) to Zotero API. Enqueues background upload if needed.
    func submit() {
        guard self.state.attachmentState.isSubmittable else {
            DDLogError("ExtensionViewModel: tried to submit unsubmittable state")
            return
        }

        self.state.isSubmitting = true

        let tags = self.state.tags.map({ TagResponse(tag: $0.name, type: $0.type) })
        let libraryId: LibraryIdentifier
        let collectionKeys: Set<String>
        let userId = Defaults.shared.userId

        switch self.state.collectionPickerState {
        case .picked(let library, let collection):
            libraryId = library.identifier
            collectionKeys = collection?.identifier.key.flatMap({ [$0] }) ?? []

        default:
            libraryId = ExtensionViewModel.defaultLibraryId
            collectionKeys = []
        }

        if var attachment = self.state.processedAttachment {
            // Update item based on settings
            switch attachment {
            case .item(let item):
                attachment = .item(item.copy(libraryId: libraryId, collectionKeys: collectionKeys, tags: (Defaults.shared.shareExtensionIncludeTags ? item.tags + tags : tags)))

            case .itemWithAttachment(let item, let attachmentData, let attachmentFile):
                let newTags = (Defaults.shared.shareExtensionIncludeTags ? item.tags + tags : tags)
                if state.collectionPickerState.libraryIsFilesEditable {
                    attachment = .itemWithAttachment(item: item.copy(libraryId: libraryId, collectionKeys: collectionKeys, tags: newTags), attachment: attachmentData, attachmentFile: attachmentFile)
                } else {
                    // Picked library doesn't allow file editing, convert attachment to item only.
                    attachment = .item(item.copy(libraryId: libraryId, collectionKeys: collectionKeys, tags: newTags))
                }

            case .file: break
            }

            switch attachment {
            case .item(let item):
                DDLogInfo("ExtensionViewModel: submit item")
                self.submit(
                    item: item,
                    linkAttachments: linkAttachments(for: item),
                    libraryId: libraryId,
                    userId: userId,
                    apiClient: self.apiClient,
                    dbStorage: self.dbStorage,
                    fileStorage: self.fileStorage,
                    schemaController: self.schemaController,
                    dateParser: self.dateParser
                )

            case .itemWithAttachment(let item, let attachmentData, let attachmentFile):
                DDLogInfo("ExtensionViewModel: submit item with attachment")
                let data = State.UploadData(
                    item: item,
                    attachmentTitle: fileStorage.isPdf(file: attachmentFile) ? "PDF" : (attachmentData["title"] as? String),
                    attachmentKey: self.state.attachmentKey,
                    attachmentData: attachmentData,
                    attachmentFile: attachmentFile,
                    linkType: .importedUrl,
                    linkAttachments: linkAttachments(for: item),
                    defaultTitle: (self.state.title ?? "Unknown"),
                    libraryId: libraryId,
                    userId: userId,
                    dateParser: self.dateParser
                )
                self.upload(data: data, apiClient: self.apiClient, dbStorage: self.dbStorage, fileStorage: self.fileStorage, webDavController: self.webDavController)

            case .file(let file, let filename):
                DDLogInfo("ExtensionViewModel: upload local file")
                let data = State.UploadData(
                    file: file,
                    filename: filename,
                    attachmentKey: self.state.attachmentKey,
                    linkType: (self.state.url == nil ? .importedFile : .importedUrl),
                    remoteUrl: self.state.url,
                    collections: collectionKeys,
                    tags: tags,
                    libraryId: libraryId,
                    userId: userId
                )
                self.upload(data: data, apiClient: self.apiClient, dbStorage: self.dbStorage, fileStorage: self.fileStorage, webDavController: self.webDavController)
            }
        } else if let url = self.state.url {
            DDLogInfo("ExtensionViewModel: submit webpage")
            let webItem = webpageItem(url: url, libraryId: libraryId, collectionKeys: collectionKeys, tags: tags)

            self.submit(
                item: webItem,
                linkAttachments: [],
                libraryId: libraryId,
                userId: userId,
                apiClient: self.apiClient,
                dbStorage: self.dbStorage,
                fileStorage: self.fileStorage,
                schemaController: self.schemaController,
                dateParser: self.dateParser
            )
        } else {
            DDLogInfo("ExtensionViewModel: nothing to submit")
        }

        func linkAttachments(for item: ItemResponse) -> [ItemResponse] {
            return state.linkAttachments.compactMap({ ItemResponse(translatorLinkAttachment: $0, parentKey: item.key, libraryId: libraryId) })
        }
    }

    /// Creates a webpage item for the shared page, used when translation doesn't find any metadata.
    private func webpageItem(url: String, libraryId: LibraryIdentifier, collectionKeys: Set<String>, tags: [TagResponse]) -> ItemResponse {
        let date = Date()
        let fields: [KeyBaseKeyPair: String] = [
            KeyBaseKeyPair(key: FieldKeys.Item.Attachment.url, baseKey: nil): url,
            KeyBaseKeyPair(key: FieldKeys.Item.title, baseKey: nil): (state.title ?? "Unknown"),
            KeyBaseKeyPair(key: FieldKeys.Item.accessDate, baseKey: nil): Formatter.iso8601.string(from: date)
        ]

        return ItemResponse(
            rawType: ItemTypes.webpage,
            key: KeyGenerator.newKey,
            library: LibraryResponse(libraryId: libraryId),
            parentKey: nil,
            collectionKeys: collectionKeys,
            links: nil,
            parsedDate: nil,
            isTrash: false,
            version: 0,
            dateModified: date,
            dateAdded: date,
            fields: fields,
            tags: tags,
            creators: [],
            relations: [:],
            createdBy: nil,
            lastModifiedBy: nil,
            rects: nil,
            paths: nil,
            lastRead: nil
        )
    }

    /// Used for item without file attachment. Creates DB models of item and its link attachments and submits them to Zotero API.
    /// - parameter item: Parsed item to submit.
    /// - parameter linkAttachments: `linked_url` child attachments of `item` to submit.
    /// - parameter libraryId: Identifier of library to which the item will be submitted.
    /// - parameter apiClient: API client
    /// - parameter dbStorage: Database storage
    /// - parameter fileStorage: File storage
    /// - parameter schemaController: Schema controller for validating item type and field types.
    /// - parameter dateParser: Date parser for item creation
    private func submit(
        item: ItemResponse,
        linkAttachments: [ItemResponse],
        libraryId: LibraryIdentifier,
        userId: Int,
        apiClient: ApiClient,
        dbStorage: DbStorage,
        fileStorage: FileStorage,
        schemaController: SchemaController,
        dateParser: DateParser
    ) {
        create(items: [item] + linkAttachments, libraryId: libraryId, schemaController: schemaController, dateParser: dateParser, queue: backgroundQueue)
            .subscribe(on: backgroundScheduler)
            .flatMap { [weak self] parameters, changeUuids -> Single<()> in
                guard let self else { return Single.error(State.AttachmentState.Error.expired) }
                return submitItems(
                    parameters: parameters,
                    changeUuids: changeUuids,
                    linkAttachmentKeys: Set(linkAttachments.map({ $0.key })),
                    libraryId: libraryId,
                    userId: userId,
                    apiClient: apiClient,
                    dbStorage: dbStorage,
                    fileStorage: fileStorage
                )
            }
            .observe(on: MainScheduler.instance)
            .subscribe(onSuccess: { [weak self] _ in
                self?.state.isDone = true
            }, onFailure: { [weak self] error in
                guard let self = self else { return }
                DDLogError("ExtensionViewModel: could not submit standalone item - \(error)")
                handleSubmission(error: attachmentError(from: error, libraryId: libraryId), parentKey: item.key, libraryId: libraryId)
            })
            .disposed(by: disposeBag)

        /// Creates `RItem` instances in DB. Parent items have to precede their children.
        /// - parameter items: Parsed items to be created.
        /// - parameter schemaController: Schema controller for validating item type and field types.
        /// - returns: `Single` with `updateParameters` of created `RItem`s.
        func create(items: [ItemResponse], libraryId: LibraryIdentifier, schemaController: SchemaController, dateParser: DateParser, queue: DispatchQueue) -> Single<([[String: Any]], [String: [String]])> {
            return Single.create { subscriber -> Disposable in
                DDLogInfo("ExtensionViewModel: create \(items.count) db item(s)")

                do {
                    var changeUuids: [String: [String]] = [:]
                    var parameters: [[String: Any]] = []

                    try dbStorage.perform(on: queue, with: { coordinator in
                        if let collectionKey = items.first?.collectionKeys.first {
                            try coordinator.perform(request: UpdateCollectionLastUsedDbRequest(key: collectionKey, libraryId: libraryId))
                        }

                        for item in items {
                            let request = CreateBackendItemDbRequest(item: item, schemaController: schemaController, dateParser: dateParser)
                            let item = try coordinator.perform(request: request)
                            parameters.append(item.updateParameters ?? [:])
                            changeUuids[item.key] = Array(item.changes.map({ $0.identifier }))
                        }

                        coordinator.invalidate()
                    })

                    subscriber(.success((parameters, changeUuids)))
                } catch let error {
                    subscriber(.failure(error))
                }

                return Disposables.create()
            }
        }
    }

    private func attachmentError(from error: Error, libraryId: LibraryIdentifier?) -> State.AttachmentState.Error {
        if let error = error as? State.AttachmentState.Error {
            return error
        }
        if let error = error as? WebDavError.Verification {
            DDLogError("ExtensionViewModel: webdav verification failed - \(error)")
            return .webDavNotVerified
        }
        if let error = error as? WebDavError.Upload {
            DDLogError("ExtensionViewModel: webdav upload failed - \(error)")
            switch error {
            case .cantCreatePropData:
                return .webDavFailure

            case .apiError(let alamoError, _):
                return webDavError(from: alamoError)
            }
        }
        if let error = error as? WebDavError.Download {
            DDLogError("ExtensionViewModel: webdav download failed - \(error)")
            return .webDavFailure
        }
        if let error = error as? Parsing.Error {
            DDLogError("ExtensionViewModel: could not parse item - \(error)")
            return .parseError(error)
        }
        if let error = error as? SchemaError {
            DDLogError("ExtensionViewModel: schema failed - \(error)")
            return .schemaError(error)
        }
        if let error = error as? SyncActionError {
            switch error {
            case .submitUpdateFailures(let responses):
                guard let response = responses.first else { return .unknown }
                return alamoErrorRequiresAbort(.responseValidationFailed(reason: .unacceptableStatusCode(code: response.code)), url: nil, libraryId: libraryId)

            case .authorizationFailed(let statusCode, _, _):
                return alamoErrorRequiresAbort(.responseValidationFailed(reason: .unacceptableStatusCode(code: statusCode)), url: nil, libraryId: libraryId)

            default:
                return .unknown
            }
        }
        if let error = error as? TranslationWebViewHandler.Error {
            return .webViewError(error)
        }
        if let responseError = error as? AFResponseError {
            return alamoErrorRequiresAbort(responseError.error, url: responseError.url, libraryId: libraryId)
        }
        if let alamoError = error as? AFError {
            return alamoErrorRequiresAbort(alamoError, url: nil, libraryId: libraryId)
        }
        if case RxError.timeout = error {
            return .cantLoadWebData
        }
        if case WebViewHandler.Error.loadTimedOut = error {
            return .cantLoadWebData
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code != NSURLErrorCancelled {
            // The shared page couldn't be loaded (no connection, server not found or not responding, ...).
            return .cantLoadWebData
        }
        if nsError.domain == "WebKitErrorDomain",
           nsError.code == 102,
           let failingUrl = nsError.userInfo["NSErrorFailingURLStringKey"] as? String,
           failingUrl.starts(with: "x-safari-https://") || failingUrl.starts(with: "x-safari-http://") {
            return .requiresBrowser
        }
        return .unknown

        func webDavError(from error: AFError) -> State.AttachmentState.Error {
            switch error {
            case .responseValidationFailed(let reason):
                switch reason {
                case .unacceptableStatusCode(let code):
                    switch code {
                    case 401:
                        return .webDavUnauthorized
                        
                    case 403:
                        return .webDavForbidden

                    default:
                        break
                    }

                default:
                    break
                }

            default:
                break
            }
            return .webDavFailure
        }

        func alamoErrorRequiresAbort(_ error: AFError, url: URL?, libraryId: LibraryIdentifier?) -> State.AttachmentState.Error {
            let defaultError: State.AttachmentState.Error = (url?.absoluteString ?? ApiConstants.baseUrlString).contains(ApiConstants.baseUrlString) ? .apiFailure : .webDavFailure
            switch error {
            case .responseValidationFailed(let reason):
                switch reason {
                case .unacceptableStatusCode(let code):
                    if let libraryId {
                        switch code {
                        case 413:
                            return .quotaLimit(libraryId)

                        case 403:
                            return .forbidden(libraryId)

                        default:
                            break
                        }
                    }
                    return defaultError

                default:
                    return defaultError
                }

            default:
                return defaultError
            }
        }
    }

    /// Used for file uploads. Prepares the item(s) for upload and enqueues a background upload.
    /// - parameter data: Data for upload.
    /// - parameter apiClient: API client
    /// - parameter dbStorage: Database storage
    /// - parameter fileStorage: File storage
    private func upload(data: State.UploadData, apiClient: ApiClient, dbStorage: DbStorage, fileStorage: FileStorage, webDavController: WebDavController) {
        if Defaults.shared.webDavEnabled {
            uploadToWebDav(data: data, apiClient: apiClient, dbStorage: dbStorage, fileStorage: fileStorage, webDavController: webDavController)
        } else {
            uploadToZotero(data: data, apiClient: apiClient, dbStorage: dbStorage, fileStorage: fileStorage)
        }

        func uploadToZotero(data: State.UploadData, apiClient: ApiClient, dbStorage: DbStorage, fileStorage: FileStorage) {
            let authorize = submit(data: data, apiClient: apiClient, dbStorage: dbStorage, fileStorage: fileStorage)
                .flatMap { [weak self] submissionData -> Single<(AuthorizeUploadResponse, String)> in
                    guard let self else { return Single.error(State.AttachmentState.Error.expired) }
                    return AuthorizeUploadSyncAction(
                        key: data.attachment.key,
                        filename: data.filename,
                        filesize: submissionData.filesize,
                        md5: submissionData.md5,
                        mtime: submissionData.mtime,
                        libraryId: data.libraryId,
                        userId: data.userId,
                        oldMd5: nil,
                        apiClient: apiClient,
                        queue: backgroundQueue,
                        scheduler: backgroundScheduler
                    ).result
                    .flatMap({ return Single.just(($0, submissionData.md5)) })
                }

            authorize.flatMap { [weak self] response, md5 -> Single<()> in
                guard let self else { return Single.error(State.AttachmentState.Error.expired) }

                switch response {
                case .exists(let version):
                    DDLogInfo("ExtensionViewModel: file exists remotely")
                    do {
                        let request = MarkAttachmentUploadedDbRequest(libraryId: data.libraryId, key: data.attachment.key, version: version)
                        try dbStorage.perform(request: request, on: self.backgroundQueue)
                        return Single.just(())
                    } catch let error {
                        return Single.error(error)
                    }

                case .new(let response):
                    DDLogInfo("ExtensionViewModel: upload authorized")
                    // sessionId and size are set by background uploader.
                    let upload = BackgroundUpload(
                        type: .zotero(uploadKey: response.uploadKey),
                        key: state.attachmentKey,
                        libraryId: data.libraryId,
                        userId: data.userId,
                        remoteUrl: response.url,
                        fileUrl: data.file.createUrl(),
                        md5: md5,
                        date: Date()
                    )
                    return backgroundUploader.start(
                        upload: upload,
                        filename: data.filename,
                        mimeType: data.file.mimeType,
                        parameters: response.params,
                        headers: ["If-None-Match": "*"],
                        delegate: backgroundUploadObserver
                    )
                    .flatMap({ [weak self] session in
                        guard let self else { return Single.error(State.AttachmentState.Error.expired) }
                        backgroundUploadObserver.startObservingInShareExtension(session: session)
                        return Single.just(())
                    })
                }
            }
            .observe(on: MainScheduler.instance)
            .subscribe(onSuccess: { [weak self] _ in
                self?.state.isDone = true
            }, onFailure: { [weak self] error in
                guard let self else { return }
                DDLogError("ExtensionViewModel: could not submit item or attachment - \(error)")
                handleSubmission(error: attachmentError(from: error, libraryId: data.libraryId), parentKey: data.parentKey, libraryId: data.libraryId)
            })
            .disposed(by: self.disposeBag)
        }

        func uploadToWebDav(data: State.UploadData, apiClient: ApiClient, dbStorage: DbStorage, fileStorage: FileStorage, webDavController: WebDavController) {
            let prepare = submit(data: data, apiClient: apiClient, dbStorage: dbStorage, fileStorage: fileStorage)
                .flatMap { [weak self] submissionData -> Single<(WebDavUploadResult, SubmissionData)> in
                    guard let self else { return Single.error(State.AttachmentState.Error.expired) }
                    return webDavController.prepareForUpload(key: data.attachment.key, mtime: submissionData.mtime, hash: submissionData.md5, file: data.file, queue: backgroundQueue)
                    .flatMap({ return Single.just(($0, submissionData)) })
                }

            prepare.flatMap { [weak self] response, submissionData -> Single<()> in
                guard let self else { return Single.error(State.AttachmentState.Error.expired) }

                switch response {
                case .exists:
                    DDLogInfo("ExtensionViewModel: file exists remotely")
                    do {
                        let request = MarkAttachmentUploadedDbRequest(libraryId: data.libraryId, key: data.attachment.key, version: nil)
                        try dbStorage.perform(request: request, on: backgroundQueue)
                        return Single.just(())
                    } catch let error {
                        return Single.error(error)
                    }

                case .new(let url, let file):
                    DDLogInfo("ExtensionViewModel: upload authorized")
                    let upload = BackgroundUpload(
                        type: .webdav(mtime: submissionData.mtime),
                        key: state.attachmentKey,
                        libraryId: data.libraryId,
                        userId: data.userId,
                        remoteUrl: url,
                        fileUrl: file.createUrl(),
                        md5: submissionData.md5,
                        date: Date()
                    )
                    return backgroundUploader.start(
                        upload: upload,
                        filename: (data.attachment.key + ".zip"),
                        mimeType: ExtensionViewModel.zipMimetype,
                        parameters: [:],
                        headers: [:],
                        delegate: backgroundUploadObserver
                    )
                    .flatMap({ [weak self] session in
                        guard let self else { return Single.error(State.AttachmentState.Error.expired) }
                        backgroundUploadObserver.startObservingInShareExtension(session: session)
                        return Single.just(())
                    })
                }
            }
            .observe(on: MainScheduler.instance)
            .subscribe(onSuccess: { [weak self] _ in
                self?.state.isDone = true
            }, onFailure: { [weak self] error in
                guard let self else { return }
                DDLogError("ExtensionViewModel: could not submit item or attachment to webdav - \(error)")
                handleSubmission(error: attachmentError(from: error, libraryId: data.libraryId), parentKey: data.parentKey, libraryId: data.libraryId)
            })
            .disposed(by: disposeBag)
        }

        func submit(data: State.UploadData, apiClient: ApiClient, dbStorage: DbStorage, fileStorage: FileStorage) -> Single<SubmissionData> {
            switch data.type {
            case .file(let location, let collections, let tags):
                DDLogInfo("ExtensionViewModel: prepare upload for local file")
                return prepareAndSubmit(
                    attachment: data.attachment,
                    collections: collections,
                    tags: tags,
                    file: data.file,
                    tmpFile: location,
                    libraryId: data.libraryId,
                    userId: data.userId,
                    apiClient: apiClient,
                    dbStorage: dbStorage,
                    fileStorage: fileStorage
                )

            case .translated(let item, let location, let linkAttachments):
                DDLogInfo("ExtensionViewModel: prepare upload for local file")
                return prepareAndSubmit(
                    item: item,
                    attachment: data.attachment,
                    linkAttachments: linkAttachments,
                    file: data.file,
                    tmpFile: location,
                    libraryId: data.libraryId,
                    userId: data.userId,
                    apiClient: apiClient,
                    dbStorage: dbStorage,
                    fileStorage: fileStorage
                )
            }
        }
    }

    /// Submits new items to Zotero API. Parent item (and its file attachment) are submitted first and their failure fails the submission. Link attachments are submitted afterwards
    /// and their failure is only logged, so that they don't block file upload or report an error for already saved parent. Link attachments which failed to submit stay in DB
    /// and are submitted by sync in the main app.
    /// - parameter parameters: Update parameters of new items. Parent items have to precede their children.
    /// - parameter changeUuids: Change uuids of new items keyed by item key.
    /// - parameter linkAttachmentKeys: Keys of link attachments in `parameters`.
    private func submitItems(
        parameters: [[String: Any]],
        changeUuids: [String: [String]],
        linkAttachmentKeys: Set<String>,
        libraryId: LibraryIdentifier,
        userId: Int,
        apiClient: ApiClient,
        dbStorage: DbStorage,
        fileStorage: FileStorage
    ) -> Single<()> {
        var itemParameters: [[String: Any]] = []
        var linkParameters: [[String: Any]] = []
        for params in parameters {
            if let key = params["key"] as? String, linkAttachmentKeys.contains(key) {
                linkParameters.append(params)
            } else {
                itemParameters.append(params)
            }
        }

        return submitInBatches(parameters: itemParameters, changeUuids: changeUuids, libraryId: libraryId, userId: userId, apiClient: apiClient, dbStorage: dbStorage, fileStorage: fileStorage)
            .flatMap { [weak self] in
                guard let self, !linkParameters.isEmpty else { return Single.just(()) }
                return submitInBatches(parameters: linkParameters, changeUuids: changeUuids, libraryId: libraryId, userId: userId, apiClient: apiClient, dbStorage: dbStorage, fileStorage: fileStorage)
                    .catch { error in
                        DDLogError("ExtensionViewModel: could not submit link attachments - \(error)")
                        return Single.just(())
                    }
            }
    }

    /// Submits new items to Zotero API. The API accepts at most `WriteBatch.maxCount` objects per request, so parameters are split into batches, which are submitted in order,
    /// so that parent items are created before their children.
    /// - parameter parameters: Update parameters of new items. Parent items have to precede their children.
    /// - parameter changeUuids: Change uuids of new items keyed by item key.
    private func submitInBatches(
        parameters: [[String: Any]],
        changeUuids: [String: [String]],
        libraryId: LibraryIdentifier,
        userId: Int,
        apiClient: ApiClient,
        dbStorage: DbStorage,
        fileStorage: FileStorage
    ) -> Single<()> {
        let batches = parameters.chunked(into: WriteBatch.maxCount)
        if batches.count > 1 {
            DDLogInfo("ExtensionViewModel: submit \(parameters.count) items in \(batches.count) batches")
        }
        return batches.reduce(Single.just(())) { result, batch in
            return result.flatMap { [weak self] in
                guard let self else { return Single.error(State.AttachmentState.Error.expired) }
                let keys = Set(batch.compactMap({ $0["key"] as? String }))
                return SubmitUpdateSyncAction(
                    parameters: batch,
                    changeUuids: changeUuids.filter({ keys.contains($0.key) }),
                    sinceVersion: nil,
                    object: .item,
                    libraryId: libraryId,
                    userId: userId,
                    updateLibraryVersion: false,
                    apiClient: apiClient,
                    dbStorage: dbStorage,
                    fileStorage: fileStorage,
                    schemaController: schemaController,
                    dateParser: dateParser,
                    queue: backgroundQueue,
                    scheduler: backgroundScheduler
                )
                .result
                .flatMap { _, error in
                    guard let error else { return Single.just(()) }
                    return Single.error(error)
                }
            }
        }
    }

    private func handleSubmission(error: State.AttachmentState.Error, parentKey: String, libraryId: LibraryIdentifier) {
        switch error {
        case .apiFailure, .quotaLimit:
            break

        default:
            backgroundQueue.async { [weak self] in
                guard let self else { return }
                try? dbStorage.perform(request: DeleteFailedItemsDbRequest(key: parentKey, libraryId: libraryId), on: backgroundQueue)
            }
        }

        var state = self.state
        state.attachmentState = .failed(error)
        state.isSubmitting = false
        self.state = state
    }

    /// Prepares for file upload. Copies local file to new location appropriate for new item. Creates `RItem` instance in DB for attachment. Submits new `RItem`s to Zotero API.
    /// - parameter attachment: Attachment to be created and submitted.
    /// - parameter collections: Collections to which the attachment is assigned.
    /// - parameter tags: Tags picked by user.
    /// - parameter file: File to upload.
    /// - parameter tmpFile: Original file.
    /// - parameter filename: Filename of file to upload.
    /// - parameter libraryId: Identifier of library to which items will be submitted.
    /// - parameter userId: Id of current user.
    /// - parameter apiClient: API client.
    /// - parameter dbStorage: Database storage.
    /// - parameter fileStorage: File storage.
    /// - parameter webDavController: WebDAV controller.
    /// - returns: `Single` with Authorization response and md5 hash of file.
    private func prepareAndSubmit(
        attachment: Attachment,
        collections: Set<String>,
        tags: [TagResponse],
        file: File,
        tmpFile: File,
        libraryId: LibraryIdentifier,
        userId: Int,
        apiClient: ApiClient,
        dbStorage: DbStorage,
        fileStorage: FileStorage
    ) -> Single<SubmissionData> {
        return moveFile(from: tmpFile, to: file)
            .subscribe(on: backgroundScheduler)
            .flatMap { [weak self] filesize -> Single<([String: Any], [String: [String]], SubmissionData)> in
                guard let self else { return Single.error(State.AttachmentState.Error.expired) }
                return create(attachment: attachment, collections: collections, tags: tags, queue: backgroundQueue)
                    .flatMap({ Single.just(($0, $1, SubmissionData(filesize: filesize, md5: $2, mtime: $3))) })
                    .do(onError: { [weak self] _ in
                        // If attachment item couldn't be created in DB, remove the moved file if possible, it won't be processed even from the main app
                        try? self?.fileStorage.remove(file)
                    })
            }
            .flatMap { [weak self] parameters, changeUuids, data -> Single<SubmissionData> in
                guard let self else { return Single.error(State.AttachmentState.Error.expired) }
                return SubmitUpdateSyncAction(
                    parameters: [parameters],
                    changeUuids: changeUuids,
                    sinceVersion: nil,
                    object: .item,
                    libraryId: libraryId,
                    userId: userId,
                    updateLibraryVersion: false,
                    apiClient: apiClient,
                    dbStorage: dbStorage,
                    fileStorage: fileStorage,
                    schemaController: schemaController,
                    dateParser: dateParser,
                    queue: backgroundQueue,
                    scheduler: backgroundScheduler
                )
                .result
                .flatMap { _, error in
                    guard let error else { return Single.just(data) }
                    return Single.error(error)
                }
            }
    }

    /// Prepares for file upload. Moves file to new location appropriate for new item. Creates `RItem` instances in DB for item and attachment. Submits new `RItem`s to Zotero API.
    /// - parameter item: Item to be created and submitted.
    /// - parameter attachment: Attachment to be created and submitted.
    /// - parameter linkAttachments: `linked_url` child attachments of `item` to be created and submitted.
    /// - parameter file: File to upload.
    /// - parameter tmpFile: Original file.
    /// - parameter filename: Filename of file to upload.
    /// - parameter libraryId: Identifier of library to which items will be submitted.
    /// - parameter userId: Id of current user.
    /// - parameter apiClient: API client
    /// - parameter dbStorage: Database storage
    /// - parameter fileStorage: File storage
    /// - returns: `Single` with Authorization response and md5 hash of file.
    private func prepareAndSubmit(
        item: ItemResponse,
        attachment: Attachment,
        linkAttachments: [ItemResponse],
        file: File,
        tmpFile: File,
        libraryId: LibraryIdentifier,
        userId: Int,
        apiClient: ApiClient,
        dbStorage: DbStorage,
        fileStorage: FileStorage
    ) -> Single<SubmissionData> {
        return moveFile(from: tmpFile, to: file)
            .subscribe(on: backgroundScheduler)
            .flatMap { [weak self] filesize -> Single<([[String: Any]], [String: [String]], SubmissionData)> in
                guard let self else { return Single.error(State.AttachmentState.Error.expired) }
                return createItems(item: item, attachment: attachment, linkAttachments: linkAttachments, queue: backgroundQueue)
                    .flatMap({ Single.just(($0, $1, SubmissionData(filesize: filesize, md5: $2, mtime: $3))) })
                    .do(onError: { [weak self] _ in
                        // If attachment item couldn't be created in DB, remove the moved file if possible, it won't be processed even from the main app
                        try? self?.fileStorage.remove(file)
                    })
            }
            .flatMap { [weak self] parameters, changeUuids, data -> Single<SubmissionData> in
                guard let self else { return Single.error(State.AttachmentState.Error.expired) }
                return submitItems(
                    parameters: parameters,
                    changeUuids: changeUuids,
                    linkAttachmentKeys: Set(linkAttachments.map({ $0.key })),
                    libraryId: libraryId,
                    userId: userId,
                    apiClient: apiClient,
                    dbStorage: dbStorage,
                    fileStorage: fileStorage
                )
                .map({ data })
            }
    }

    /// Moves downloaded file from temporary folder to file appropriate for given attachment item.
    /// - parameter from: `File` where from the file is being moved.
    /// - parameter to: `File` where the file needs to be moved.
    /// - returns: `Single` with size of file.
    private func moveFile(from fromFile: File, to toFile: File) -> Single<UInt64> {
        return Single.create { subscriber -> Disposable in
            DDLogInfo("ExtensionViewModel: move file to attachment folder")

            do {
                let size = self.fileStorage.size(of: fromFile)
                if size == 0 {
                    subscriber(.failure(State.AttachmentState.Error.fileMissing))
                    return Disposables.create()
                }
                try self.fileStorage.move(from: fromFile, to: toFile)
                subscriber(.success(size))
            } catch let error {
                DDLogError("ExtensionViewModel: can't move file: \(error)")
                // If tmp file couldn't be moved, remove it if it's there
                try? self.fileStorage.remove(fromFile)
                subscriber(.failure(State.AttachmentState.Error.fileMissing))
            }

            return Disposables.create()
        }
    }

    /// Copies local file from temporary folder to file appropriate for given attachment item.
    /// - parameter from: `File` where from the file is being moved.
    /// - parameter to: `File` where the file needs to be moved.
    /// - returns: `Single` with size of file.
    private func copyFile(from path: String, to toFile: File) -> Single<UInt64> {
        return Single.create { subscriber -> Disposable in
            DDLogInfo("ExtensionViewModel: copy file to attachment folder")

            do {
                let size = self.fileStorage.size(of: path)
                if size == 0 {
                    subscriber(.failure(State.AttachmentState.Error.fileMissing))
                    return Disposables.create()
                }
                try self.fileStorage.copy(from: path, to: toFile)
                subscriber(.success(size))
            } catch let error {
                DDLogError("ExtensionViewModel: can't copy file: \(error)")
                subscriber(.failure(State.AttachmentState.Error.fileMissing))
            }

            return Disposables.create()
        }
    }

    /// Creates `RItem` instances in DB from parsed item and attachements.
    /// - parameter item: Parsed item to be created.
    /// - parameter attachment: Parsed attachment to be created.
    /// - parameter linkAttachments: Parsed `linked_url` child attachments of `item` to be created.
    /// - returns: `Single` with `updateParameters` of all new items, md5 and mtime of attachment.
    private func createItems(item: ItemResponse, attachment: Attachment, linkAttachments: [ItemResponse], queue: DispatchQueue) -> Single<([[String: Any]], [String: [String]], String, Int)> {
        return Single.create { subscriber -> Disposable in
            DDLogInfo("ExtensionViewModel: create item and attachment db items")

            do {
                var parameters: [[String: Any]] = []
                var changeUuids: [String: [String]] = [:]
                var mtime: Int?
                var md5: String?

                try self.dbStorage.perform(on: queue, with: { coordinator in
                    if let collectionKey = item.collectionKeys.first {
                        try coordinator.perform(request: UpdateCollectionLastUsedDbRequest(key: collectionKey, libraryId: attachment.libraryId))
                    }

                    let request = CreateItemWithAttachmentDbRequest(item: item, attachment: attachment, schemaController: self.schemaController, dateParser: self.dateParser)
                    let (item, attachment) = try coordinator.perform(request: request)

                    if let updateParameters = item.updateParameters {
                        parameters.append(updateParameters)
                    }
                    if let updateParameters = attachment.updateParameters {
                        parameters.append(updateParameters)
                    }
                    changeUuids = [item.key: Array(item.changes.map({ $0.identifier })), attachment.key: Array(attachment.changes.map({ $0.identifier }))]

                    for linkAttachment in linkAttachments {
                        let request = CreateBackendItemDbRequest(item: linkAttachment, schemaController: self.schemaController, dateParser: self.dateParser)
                        let linkAttachment = try coordinator.perform(request: request)
                        if let updateParameters = linkAttachment.updateParameters {
                            parameters.append(updateParameters)
                        }
                        changeUuids[linkAttachment.key] = Array(linkAttachment.changes.map({ $0.identifier }))
                    }

                    mtime = attachment.fields.filter(.key(FieldKeys.Item.Attachment.mtime)).first.flatMap({ Int($0.value) })
                    md5 = attachment.fields.filter(.key(FieldKeys.Item.Attachment.md5)).first?.value

                    coordinator.invalidate()
                })

                guard let mtime = mtime else { throw State.AttachmentState.Error.mtimeMissing }
                guard let md5 = md5 else { throw State.AttachmentState.Error.md5Missing }

                subscriber(.success((parameters, changeUuids, md5, mtime)))
            } catch let error {
                subscriber(.failure(error))
            }

            return Disposables.create()
        }
    }

    /// Creates `RItem` instance in DB from parsed attachement.
    /// - parameter attachment: Parsed attachment to be created.
    /// - parameter collections: Set of collections to which the attachment is assigned.
    /// - parameter tags: Tags picked by user.
    /// - returns: `Single` with `updateParameters` of both new items, md5 and mtime of attachment.
    private func create(attachment: Attachment, collections: Set<String>, tags: [TagResponse], queue: DispatchQueue) -> Single<([String: Any], [String: [String]], String, Int)> {
        return Single.create { subscriber -> Disposable in
            DDLogInfo("ExtensionViewModel: create attachment db item")

            let localizedType = self.schemaController.localized(itemType: ItemTypes.attachment) ?? ""

            do {
                var updateParameters: [String: Any]?
                var changeUuids: [String: [String]]?
                var md5: String?
                var mtime: Int?

                try self.dbStorage.perform(on: queue, with: { coordinator in
                    if let collectionKey = collections.first {
                        try coordinator.perform(request: UpdateCollectionLastUsedDbRequest(key: collectionKey, libraryId: attachment.libraryId))
                    }

                    let request = CreateAttachmentDbRequest(attachment: attachment, parentKey: nil, localizedType: localizedType, includeAccessDate: attachment.hasUrl, collections: collections, tags: tags)
                    let attachment = try coordinator.perform(request: request)

                    updateParameters = attachment.updateParameters
                    changeUuids = [attachment.key: Array(attachment.changes.map({ $0.identifier }))]
                    mtime = attachment.fields.filter(.key(FieldKeys.Item.Attachment.mtime)).first.flatMap({ Int($0.value) })
                    md5 = attachment.fields.filter(.key(FieldKeys.Item.Attachment.md5)).first?.value

                    coordinator.invalidate()
                })

                guard let mtime = mtime else { throw State.AttachmentState.Error.mtimeMissing }
                guard let md5 = md5 else { throw State.AttachmentState.Error.md5Missing }

                subscriber(.success(((updateParameters ?? [:]), (changeUuids ?? [:]), md5, mtime)))
            } catch let error {
                subscriber(.failure(error))
            }

            return Disposables.create()
        }
    }

    // MARK: - Collection picker

    func set(collection: Collection?, library: Library) {
        self.updateSelected(collection: collection, library: library) { state in
            if let new = state.recents.first(where: { $0.collection?.identifier == collection?.identifier && $0.library.identifier == library.identifier }) {
                if new.isRecent && !state.recents[0].isRecent {
                    state.recents.removeFirst()
                }
            } else {
                if !state.recents[0].isRecent {
                    state.recents[0] = RecentData(collection: collection, library: library, isRecent: false)
                } else {
                    state.recents.insert(RecentData(collection: collection, library: library, isRecent: false), at: 0)
                }
            }
        }
    }

    func setFromRecent(collection: Collection?, library: Library) {
        self.updateSelected(collection: collection, library: library)
    }

    private func updateSelected(collection: Collection?, library: Library, additionalStateChange: ((inout State) -> Void)? = nil) {
        var state = self.state
        state.selectedLibraryId = library.identifier
        state.selectedCollectionId = collection?.identifier ?? Collection(custom: .all).identifier
        state.collectionPickerState = .picked(library, collection)
        if let change = additionalStateChange {
            change(&state)
        }
        self.state = state

        Defaults.shared.selectedCollectionId = state.selectedCollectionId
        Defaults.shared.selectedLibraryId = state.selectedLibraryId
    }

    // MARK: - Tag picker

    func set(tags: [Tag]) {
        self.state.tags = tags
    }

    // MARK: - Sync

    private func setupSyncObserving() {
        self.syncController.observable
                           .observe(on: MainScheduler.instance)
                           .subscribe(onNext: { [weak self] data in
                               self?.finishSync(successful: (data == nil))
                           })
                           .disposed(by: self.disposeBag)
    }

    private func finishSync(successful: Bool) {
        guard successful else {
            self.state.collectionPickerState = .failed
            return
        }

        do {
            var library: Library?
            var collection: Collection?
            var recents: [RecentData] = []

            try self.dbStorage.perform(on: .main, with: { coordinator in
                let request = ReadCollectionAndLibraryDbRequest(collectionId: self.state.selectedCollectionId, libraryId: self.state.selectedLibraryId)
                let (_collection, _library) = try coordinator.perform(request: request)

                let recentCollections = try coordinator.perform(request: ReadRecentCollections(excluding: nil))

                recents = recentCollections
                library = _library
                switch self.state.selectedCollectionId {
                case .collection:
                    collection = _collection

                default:
                    break
                }
            })

            guard let library = library else { return }

            if !recents.contains(where: { $0.collection?.identifier == collection?.identifier && $0.library.identifier == library.identifier }) {
                recents.insert(RecentData(collection: collection, library: library, isRecent: false), at: 0)
            }

            var state = self.state
            state.collectionPickerState = .picked(library, collection)
            state.recents = recents
            self.state = state
        } catch let error {
            DDLogError("ExtensionViewModel: can't load collections - \(error)")
            let library = Library(identifier: ExtensionViewModel.defaultLibraryId, name: RCustomLibraryType.myLibrary.libraryName, metadataEditable: true, filesEditable: true)
            self.state.collectionPickerState = .picked(library, nil)
        }
    }
}
