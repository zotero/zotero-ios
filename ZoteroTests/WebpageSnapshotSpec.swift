//
//  WebpageSnapshotSpec.swift
//  ZoteroTests
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

@testable import Zotero

import Foundation

import Nimble
import Quick

final class WebpageSnapshotSpec: QuickSpec {
    override class func spec() {
        describe("a webpage snapshot") {
            context("choosing the requested attachment") {
                it("picks the HTML attachment") {
                    let attachments: [[String: Any]] = [
                        ["title": "Full Text PDF", "mimeType": "application/pdf", "url": "https://example.com/a.pdf"],
                        ["title": "Snapshot", "mimeType": "text/html"]
                    ]
                    expect(WebpageSnapshot.requestedAttachment(in: attachments)?["title"] as? String).to(equal("Snapshot"))
                }

                it("skips links marked with snapshot: false") {
                    let attachments: [[String: Any]] = [
                        ["title": "Catalog Link", "mimeType": "text/html", "snapshot": false],
                        ["title": "Snapshot", "mimeType": "text/html", "snapshot": true]
                    ]
                    expect(WebpageSnapshot.requestedAttachment(in: attachments)?["title"] as? String).to(equal("Snapshot"))
                }

                it("skips linked_url attachments") {
                    let attachments: [[String: Any]] = [
                        ["title": "Publisher Page", "mimeType": "text/html", "linkMode": "linked_url"],
                        ["title": "Snapshot", "mimeType": "text/html"]
                    ]
                    expect(WebpageSnapshot.requestedAttachment(in: attachments)?["title"] as? String).to(equal("Snapshot"))
                }

                it("returns nothing without an HTML attachment") {
                    let attachments: [[String: Any]] = [
                        ["title": "Full Text PDF", "mimeType": "application/pdf"],
                        ["title": "Catalog Link", "mimeType": "text/html", "snapshot": false]
                    ]
                    expect(WebpageSnapshot.requestedAttachment(in: attachments)).to(beNil())
                    expect(WebpageSnapshot.requestedAttachment(in: [])).to(beNil())
                }
            }

            context("naming the attachment") {
                it("uses the translator's title") {
                    expect(WebpageSnapshot.attachmentTitle(from: ["title": "Article Snapshot"])).to(equal("Article Snapshot"))
                }

                it("falls back to Snapshot") {
                    expect(WebpageSnapshot.attachmentTitle(from: ["title": ""])).to(equal(L10n.Shareext.snapshotTitle))
                    expect(WebpageSnapshot.attachmentTitle(from: [:])).to(equal(L10n.Shareext.snapshotTitle))
                    expect(WebpageSnapshot.attachmentTitle(from: nil)).to(equal(L10n.Shareext.snapshotTitle))
                }
            }

            context("deciding whether to save") {
                it("saves a single item") {
                    expect(WebpageSnapshot.shouldSave(isEnabled: true, itemCount: 1, isPickedFromList: false)).to(beTrue())
                }

                it("doesn't save when the setting is off") {
                    expect(WebpageSnapshot.shouldSave(isEnabled: false, itemCount: 1, isPickedFromList: false)).to(beFalse())
                }

                it("doesn't save for multiple items") {
                    expect(WebpageSnapshot.shouldSave(isEnabled: true, itemCount: 3, isPickedFromList: false)).to(beFalse())
                    expect(WebpageSnapshot.shouldSave(isEnabled: true, itemCount: 0, isPickedFromList: false)).to(beFalse())
                }

                it("doesn't save an item picked from a list of results") {
                    expect(WebpageSnapshot.shouldSave(isEnabled: true, itemCount: 1, isPickedFromList: true)).to(beFalse())
                }
            }

            context("storing the file") {
                it("is an HTML file") {
                    let file = Files.shareExtensionDownload(key: "AAAAAAAA", ext: WebpageSnapshot.fileExtension)
                    expect(file.ext).to(equal("html"))
                    expect(file.mimeType).to(equal(WebpageSnapshot.mimeType))
                }
            }

            context("reading the browser's viewport size") {
                it("reads the size the extension script reports") {
                    expect(WebpageSnapshot.viewportSize(from: ["width": 1032, "height": 1243])).to(equal(CGSize(width: 1032, height: 1243)))
                    expect(WebpageSnapshot.viewportSize(from: ["width": 402.5, "height": 739.4])).to(equal(CGSize(width: 403, height: 739)))
                }

                it("ignores a missing or broken size") {
                    expect(WebpageSnapshot.viewportSize(from: nil)).to(beNil())
                    expect(WebpageSnapshot.viewportSize(from: NSNull())).to(beNil())
                    expect(WebpageSnapshot.viewportSize(from: ["width": 1032])).to(beNil())
                    expect(WebpageSnapshot.viewportSize(from: ["width": "1032", "height": "1243"])).to(beNil())
                }

                it("ignores an implausible size") {
                    expect(WebpageSnapshot.viewportSize(from: ["width": 0, "height": 800])).to(beNil())
                    expect(WebpageSnapshot.viewportSize(from: ["width": 1024, "height": 50_000])).to(beNil())
                }

                it("reads the page from the script's data") {
                    let page = WebpageSnapshot.Page(scriptData: ["snapshotHtml": "<!DOCTYPE html><html></html>", "snapshotViewport": ["width": 1366, "height": 950]])
                    expect(page.html).to(equal("<!DOCTYPE html><html></html>"))
                    expect(page.viewportSize).to(equal(CGSize(width: 1366, height: 950)))

                    let emptyPage = WebpageSnapshot.Page(scriptData: ["snapshotHtml": NSNull(), "snapshotViewport": NSNull()])
                    expect(emptyPage.html).to(beNil())
                    expect(emptyPage.viewportSize).to(beNil())
                }
            }

            context("sending cookies") {
                it("treats the same host and its subdomains as the same site") {
                    expect(WebpageSnapshot.isSameSite("www.nytimes.com", as: "www.nytimes.com")).to(beTrue())
                    expect(WebpageSnapshot.isSameSite("static.nytimes.com", as: "www.nytimes.com")).to(beTrue())
                    expect(WebpageSnapshot.isSameSite("nytimes.com", as: "www.nytimes.com")).to(beTrue())
                    expect(WebpageSnapshot.isSameSite("WWW.NYTimes.com.", as: "www.nytimes.com")).to(beTrue())
                }

                it("treats other domains as other sites") {
                    expect(WebpageSnapshot.isSameSite("static01.nyt.com", as: "www.nytimes.com")).to(beFalse())
                    expect(WebpageSnapshot.isSameSite("nytimes.com.evil.com", as: "www.nytimes.com")).to(beFalse())
                }

                it("doesn't treat a country code's public second level as one site") {
                    expect(WebpageSnapshot.isSameSite("static.bbc.co.uk", as: "www.bbc.co.uk")).to(beTrue())
                    expect(WebpageSnapshot.isSameSite("www.example.co.uk", as: "www.bbc.co.uk")).to(beFalse())
                    expect(WebpageSnapshot.isSameSite("www.example.com.au", as: "www.abc.com.au")).to(beFalse())
                    expect(WebpageSnapshot.isSameSite("cdn.theguardian.co", as: "www.theguardian.co")).to(beTrue())
                }

                it("matches IP addresses exactly") {
                    expect(WebpageSnapshot.isSameSite("192.168.1.5", as: "192.168.1.5")).to(beTrue())
                    expect(WebpageSnapshot.isSameSite("10.0.1.5", as: "192.168.1.5")).to(beFalse())
                    expect(WebpageSnapshot.isSameSite("[::1]", as: "[::2]")).to(beFalse())
                }
            }
        }
    }
}
