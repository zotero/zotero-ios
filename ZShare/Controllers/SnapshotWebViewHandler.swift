//
//  SnapshotWebViewHandler.swift
//  ZShare
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation
import WebKit

import CocoaLumberjackSwift

/// Creates a single-file HTML snapshot of a shared webpage with SingleFile in a hidden web view, like the Zotero Connector.
/// SingleFile's resource requests are performed natively with the page's cookies, so they aren't blocked by CORS.
@MainActor
final class SnapshotWebViewHandler: NSObject {
    enum Error: Swift.Error {
        case missingScript(String)
        case navigationFailed(Swift.Error)
        case webContentProcessTerminated
        case invalidResult
        case timedOut
    }

    struct Result {
        let html: String
        let title: String
        let requests: Int
        let failedRequests: Int
        let fetchedBytes: Int
        /// Width of the layout viewport the page was captured at, in CSS pixels.
        let layoutWidth: Int
    }

    private static let fetchHandlerName = "singleFileFetchHandler"
    private static let scripts = ["single-file-hooks-frames", "single-file-bootstrap", "single-file", "snapshot"]

    private let webView: WKWebView
    private let session: URLSession
    private let cookies: String?
    private let userAgent: String?
    private let referrer: String?
    private var pageUrl: URL?
    private var loadContinuation: CheckedContinuation<Void, Swift.Error>?

    /// - parameter viewportSize: Size of the page's layout viewport in the browser. The page is laid out at this size, so that the snapshot keeps
    ///   what the browser showed. Without it the share sheet's size is used.
    init(webViewProvider: WebViewProvider, viewportSize: CGSize?, cookies: String?, userAgent: String?, referrer: String?) {
        self.cookies = cookies
        self.userAgent = userAgent
        self.referrer = referrer

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.httpShouldSetCookies = false
        // Short, so that resources of the page which never arrive don't use up the time the capture has.
        sessionConfiguration.timeoutIntervalForRequest = 8
        session = URLSession(configuration: sessionConfiguration)

        let configuration = WKWebViewConfiguration()
        // The page's own scripts aren't needed and could change the page. Scripts injected by the app still run.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        webView = webViewProvider.addWebView(configuration: configuration)
        // SingleFile drops hidden elements, so lay the page out at the browser's size (on iPad wider than the share sheet).
        let size = viewportSize ?? webView.superview?.bounds.size ?? CGSize(width: 390, height: 844)
        webView.frame = CGRect(origin: .zero, size: size)

        super.init()

        webView.navigationDelegate = self
        if let userAgent, !userAgent.isEmpty {
            webView.customUserAgent = userAgent
        }
        configuration.userContentController.addScriptMessageHandler(WeakScriptMessageHandler(handler: self), contentWorld: .page, name: Self.fetchHandlerName)
#if DEBUG
        webView.isInspectable = true
#endif
    }

    func tearDown() {
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.removeFromSuperview()
    }

    /// Loads `html` with `url` as its base URL and returns a single-file snapshot of it.
    /// - parameter useIOSOverrides: Whether to apply the iOS-specific SingleFile options in `snapshot.js` (no deferred image loading, size cap per resource).
    func capture(html: String, url: URL, useIOSOverrides: Bool = true, timeout: TimeInterval = 30) async throws -> Result {
        pageUrl = url
        return try await withTimeout(seconds: timeout) { [self] in
            try await load(html: html, baseUrl: url)
            for name in Self.scripts {
                guard let scriptUrl = Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "snapshot"), let script = try? String(contentsOf: scriptUrl, encoding: .utf8) else {
                    throw Error.missingScript(name)
                }
                // End with a value WebKit can return, since an `undefined` result fails the async call.
                _ = try await webView.evaluateJavaScript(script + "\n;true;", in: nil, contentWorld: .page)
            }
            let value = try await webView.callAsyncJavaScript(
                "return await window.ZoteroSnapshot.capture(useIOSOverrides);",
                arguments: ["useIOSOverrides": useIOSOverrides],
                in: nil,
                contentWorld: .page
            )
            guard let result = value as? [String: Any], let content = result["content"] as? String, !content.isEmpty else {
                throw Error.invalidResult
            }
            let stats = result["stats"] as? [String: Any]
            return Result(
                html: content,
                title: (result["title"] as? String) ?? "",
                requests: (stats?["requests"] as? Int) ?? 0,
                failedRequests: (stats?["failures"] as? Int) ?? 0,
                fetchedBytes: (stats?["bytes"] as? Int) ?? 0,
                layoutWidth: (result["layoutWidth"] as? Int) ?? 0
            )
        }
    }

    /// How long to wait for the page's resources before capturing it as it is.
    private static let loadPatience: TimeInterval = 10

    private func load(html: String, baseUrl: URL) async throws {
        let patience = Task { @MainActor [weak self] in
            try await Task.sleep(nanoseconds: UInt64(Self.loadPatience * 1_000_000_000))
            guard let self, loadContinuation != nil else { return }
            DDLogWarn("SnapshotWebViewHandler: page didn't finish loading, capturing it as it is")
            webView.stopLoading()
            finishLoad(with: nil)
        }
        defer { patience.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Swift.Error>) in
            loadContinuation = continuation
            webView.loadHTMLString(html, baseURL: baseUrl)
        }
    }

    private func finishLoad(with error: Swift.Error?) {
        guard let continuation = loadContinuation else { return }
        loadContinuation = nil
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }

    /// Returns the result of `operation`, or throws `Error.timedOut` if it takes longer than `seconds`.
    /// The operation isn't awaited after that, since the WebKit callbacks it waits for may never come.
    private func withTimeout<T: Sendable>(seconds: TimeInterval, operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let race = TimeoutRace<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Swift.Error>) in
                race.continuation = continuation
                let work = Task { @MainActor in
                    do {
                        race.finish(with: .success(try await operation()))
                    } catch {
                        race.finish(with: .failure(error))
                    }
                }
                race.abandon = { [weak self] error in
                    work.cancel()
                    // Resumes the operation if it's waiting for the page to load, so that it ends.
                    self?.webView.stopLoading()
                    self?.finishLoad(with: error)
                }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    race.finish(with: .failure(Error.timedOut), abandoningOperation: true)
                }
            }
        } onCancel: {
            Task { @MainActor in
                race.finish(with: .failure(CancellationError()), abandoningOperation: true)
            }
        }
    }

    // MARK: - Resource requests

    private func fetch(body: Any) async throws -> [String: Any] {
        guard let body = body as? [String: Any], let urlString = body["url"] as? String, let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        if url.scheme == "data" {
            // `URLSession` handles data URLs too, but there's no need to go through the network stack for them.
            let (data, response) = try await session.data(from: url)
            return ["status": 200, "headers": ["content-type": response.mimeType ?? ""], "body": data.base64EncodedString()]
        }
        var request = URLRequest(url: url)
        if let userAgent, !userAgent.isEmpty {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        if let referrer = (body["referrer"] as? String) ?? pageUrl?.absoluteString {
            request.setValue(referrer, forHTTPHeaderField: "Referer")
        }
        // `document.cookie` belongs to the shared page's site, so only send it there.
        if let cookies, !cookies.isEmpty, let host = url.host(percentEncoded: false), let pageHost = pageUrl?.host(percentEncoded: false), WebpageSnapshot.isSameSite(host, as: pageHost) {
            request.setValue(cookies, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: request)
        let httpResponse = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (key, value) in httpResponse?.allHeaderFields ?? [:] {
            if let key = key as? String, let value = value as? String {
                headers[key.lowercased()] = value
            }
        }
        return ["status": httpResponse?.statusCode ?? 200, "headers": headers, "body": data.base64EncodedString()]
    }
}

extension SnapshotWebViewHandler: WKScriptMessageHandlerWithReply {
    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        let body = await MainActor.run { message.body }
        do {
            let reply = try await fetch(body: body)
            return (reply, nil)
        } catch {
            DDLogWarn("SnapshotWebViewHandler: resource request failed - \(error)")
            return (nil, error.localizedDescription)
        }
    }
}

extension SnapshotWebViewHandler: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoad(with: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Swift.Error) {
        finishLoad(with: Error.navigationFailed(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Swift.Error) {
        finishLoad(with: Error.navigationFailed(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishLoad(with: Error.webContentProcessTerminated)
    }
}

/// Hands the first result, of an operation or of what limits it, to a continuation.
@MainActor
private final class TimeoutRace<T: Sendable> {
    var continuation: CheckedContinuation<T, Swift.Error>?
    /// Ends the operation's wait for the web view after another result won.
    var abandon: ((Swift.Error) -> Void)?

    func finish(with result: Swift.Result<T, Swift.Error>, abandoningOperation: Bool = false) {
        guard let continuation else { return }
        self.continuation = nil
        let abandon = self.abandon
        self.abandon = nil
        if abandoningOperation, case .failure(let error) = result {
            abandon?(error)
        }
        continuation.resume(with: result)
    }
}

/// `WKUserContentController` keeps a strong reference to its message handlers, this breaks the retain cycle.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandlerWithReply {
    private weak var handler: (any WKScriptMessageHandlerWithReply)?

    init(handler: any WKScriptMessageHandlerWithReply) {
        self.handler = handler
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let handler else { return (nil, "Snapshot handler was deallocated") }
        return await handler.userContentController(userContentController, didReceive: message)
    }
}
