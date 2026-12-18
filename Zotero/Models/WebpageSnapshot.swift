//
//  WebpageSnapshot.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

/// Rules for saving a snapshot of a shared webpage in the share extension, following the Zotero Connector.
enum WebpageSnapshot {
    static let fileExtension = "html"
    static let mimeType = "text/html"

    /// The shared page as the browser returned it, for capturing a snapshot (see `ExtensionScript.js`).
    struct Page {
        /// The whole page document. `nil` if it couldn't be created.
        let html: String?
        /// Size of the page's layout viewport in the browser, in points. `nil` if it's unknown or implausible.
        let viewportSize: CGSize?

        init(html: String?, viewportSize: CGSize?) {
            self.html = html
            self.viewportSize = viewportSize
        }

        init(scriptData: [String: Any]) {
            self.init(html: scriptData["snapshotHtml"] as? String, viewportSize: WebpageSnapshot.viewportSize(from: scriptData["snapshotViewport"]))
        }
    }

    /// Viewport sizes outside this range are treated as unknown, so that a page reporting a broken size can't make the snapshot web view
    /// tiny or huge.
    static let viewportDimensionRange: ClosedRange<CGFloat> = 200...4096

    /// Reads a `{ width, height }` viewport size reported by `ExtensionScript.js`.
    static func viewportSize(from value: Any?) -> CGSize? {
        guard let value = value as? [String: Any],
              let width = (value["width"] as? NSNumber).map({ CGFloat($0.doubleValue) }),
              let height = (value["height"] as? NSNumber).map({ CGFloat($0.doubleValue) }),
              viewportDimensionRange.contains(width),
              viewportDimensionRange.contains(height)
        else { return nil }
        return CGSize(width: width.rounded(), height: height.rounded())
    }

    /// Returns the translator attachment that asks for a snapshot of the page: the first HTML attachment that isn't a link attachment
    /// (see `ItemResponse.isTranslatorLinkAttachment`).
    static func requestedAttachment(in attachments: [[String: Any]]) -> [String: Any]? {
        return attachments.first(where: { ($0["mimeType"] as? String) == mimeType && !ItemResponse.isTranslatorLinkAttachment($0) })
    }

    /// Title for the snapshot attachment: the one the translator gave, or "Snapshot".
    static func attachmentTitle(from requestedAttachment: [String: Any]?) -> String {
        guard let title = requestedAttachment?["title"] as? String, !title.isEmpty else { return L10n.Shareext.snapshotTitle }
        return title
    }

    /// Whether a snapshot should be saved. Like the Connector, only a single item saved from the page itself gets one, not items picked
    /// from a list of results.
    static func shouldSave(isEnabled: Bool, itemCount: Int, isPickedFromList: Bool) -> Bool {
        return isEnabled && itemCount == 1 && !isPickedFromList
    }

    /// Whether `host` belongs to the same site as `pageHost`, so that the page's cookies may be sent with requests for its resources.
    ///
    /// The site is approximated without the Public Suffix List: the last two labels of the host, or the last three when the second-level
    /// label is a common public one under a country code (`bbc.co.uk`, `abc.net.au`). IP addresses must match exactly.
    static func isSameSite(_ host: String, as pageHost: String) -> Bool {
        let host = normalized(host)
        let pageHost = normalized(pageHost)
        if host == pageHost {
            return true
        }
        guard !isIPAddress(host), !isIPAddress(pageHost) else { return false }
        return site(of: host) == site(of: pageHost)
    }

    private static let publicSecondLevelLabels: Set<String> = ["ac", "co", "com", "edu", "go", "gob", "gov", "mil", "ne", "net", "or", "org"]

    private static func normalized(_ host: String) -> String {
        var host = host.lowercased()
        if host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    private static func isIPAddress(_ host: String) -> Bool {
        return host.contains(":") || host.split(separator: ".").allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) })
    }

    private static func site(of host: String) -> String {
        let labels = host.split(separator: ".")
        guard labels.count > 2 else { return host }
        let isCountryCode = labels[labels.count - 1].count == 2
        let labelCount = isCountryCode && publicSecondLevelLabels.contains(String(labels[labels.count - 2])) ? 3 : 2
        return labels.suffix(labelCount).joined(separator: ".")
    }
}
