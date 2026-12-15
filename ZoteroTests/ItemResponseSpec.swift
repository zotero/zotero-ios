//
//  ItemResponseSpec.swift
//  ZoteroTests
//
//  Created by Michal Rentka on 04/09/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

@testable import Zotero

import Nimble
import Quick

final class ItemResponseSpec: QuickSpec {
    override class func spec() {
        describe("a JSON item response") {
            var resourceName: String!
            var jsonData: [String: Any]!
            
            justBeforeEach {
                let url = Bundle(for: Self.self).url(forResource: resourceName, withExtension: "json")!
                let data = try! Data(contentsOf: url)
                jsonData = try! JSONSerialization.jsonObject(with: data, options: .allowFragments) as! [String: Any]
            }
            
            context("with all known fields") {
                beforeEach {
                    resourceName = "itemresponse_knownfields"
                }
                
                it("is parsed succesfully") {
                    expect(try ItemResponse(response: jsonData, schemaController: TestControllers.schemaController)).toNot(throwError())
                }
            }
            
            context("with unknown field") {
                beforeEach {
                    resourceName = "itemresponse_unknownfields"
                }

                it("throws exception") {
                    expect(try ItemResponse(response: jsonData, schemaController: TestControllers.schemaController)).to(throwError { (error: Error) in
                        expect {
                            guard let error = error as? SchemaError,
                                  case .unknownField(_, let fieldName) = error,
                                  fieldName == "unknownField"
                            else {
                                return .failed(reason: "Wrong exception thrown for unknown field: \(error)")
                            }
                            return .succeeded
                        }
                        .to(succeed())
                    })
                }
            }

            context("with unknown basic position fields") {
                beforeEach {
                    resourceName = "test_annotation_basic_position"
                }

                it("preserves fields") {
                    do {
                        let response = try ItemResponse(response: jsonData, schemaController: TestControllers.schemaController)
                        expect(response.fields[KeyBaseKeyPair(key: "type", baseKey: FieldKeys.Item.Annotation.position)]).to(equal("FragmentSelector"))
                        expect(response.fields[KeyBaseKeyPair(key: "conformsTo", baseKey: FieldKeys.Item.Annotation.position)]).to(equal("http://www.idpf.org/epub/linking/cfi/epub-cfi.html"))
                        expect(response.fields[KeyBaseKeyPair(key: "value", baseKey: FieldKeys.Item.Annotation.position)]).to(equal("epubcfi(/6/102!/4/2[chapter-45]/26,/1:0,/3:254)"))
                    } catch let error {
                        fail("\(error)")
                    }
                }
            }

            context("with next page rects") {
                beforeEach {
                    resourceName = "test_annotation_array_position"
                }

                it("parses next page rects separately from fields") {
                    do {
                        let response = try ItemResponse(response: jsonData, schemaController: TestControllers.schemaController)
                        expect(response.rects).to(equal([[317.014, 80.942, 556.121, 88.716], [317.014, 70.76, 399.423, 79.04]]))
                        expect(response.nextPageRects).to(equal([[65.955, 709.874, 293.106, 718.217], [54, 700.077, 269.333, 707.904]]))
                        expect(response.fields[KeyBaseKeyPair(key: FieldKeys.Item.Annotation.Position.nextPageRects, baseKey: FieldKeys.Item.Annotation.position)]).to(beNil())
                    } catch let error {
                        fail("\(error)")
                    }
                }
            }

            context("with unknown dictionary position fields") {
                beforeEach {
                    resourceName = "test_annotation_dictionary_position"
                }

                it("preserves fields") {
                    do {
                        let response = try ItemResponse(response: jsonData, schemaController: TestControllers.schemaController)

                        guard let rawRefinedBy = response.fields[KeyBaseKeyPair(key: "refinedBy", baseKey: FieldKeys.Item.Annotation.position)] else {
                            fail("refinedBy missing")
                            return
                        }

                        guard let refinedBy = try? JSONSerialization.jsonObject(with: rawRefinedBy.data(using: .utf8)!, options: .allowFragments) as? [String: Any] else {
                            fail("refinedBy invalid json \(rawRefinedBy)")
                            return
                        }

                        expect(refinedBy["type"] as? String).to(equal("TextPositionSelector"))
                        expect(refinedBy["start"] as? Int).to(equal(1536))
                        expect(refinedBy["end"] as? Int).to(equal(1705))
                    } catch let error {
                        fail("\(error)")
                    }
                }
            }
        }

        describe("a translator link attachment") {
            let libraryId: LibraryIdentifier = .custom(.myLibrary)
            let url = "https://books.google.com/books?id=uNYCAAAAMBAJ&pg=PA51"

            it("is detected from snapshot or linkMode") {
                expect(ItemResponse.isTranslatorLinkAttachment(["url": url, "snapshot": false])).to(beTrue())
                expect(ItemResponse.isTranslatorLinkAttachment(["url": url, "linkMode": "linked_url"])).to(beTrue())
                expect(ItemResponse.isTranslatorLinkAttachment(["url": url, "snapshot": true])).to(beFalse())
                expect(ItemResponse.isTranslatorLinkAttachment(["url": url, "mimeType": "application/pdf"])).to(beFalse())
            }

            it("is detected in deserialized translator JSON") {
                let json = #"[{"title": "Google Books Link", "snapshot": false, "mimeType": "text/html", "url": "\#(url)"}, {"title": "Full Text PDF", "mimeType": "application/pdf", "url": "https://example.com/a.pdf"}]"#
                let attachments = try! JSONSerialization.jsonObject(with: json.data(using: .utf8)!) as! [[String: Any]]
                expect(attachments.map({ ItemResponse.isTranslatorLinkAttachment($0) })).to(equal([true, false]))
            }

            it("creates linked_url child attachment") {
                let data: [String: Any] = ["title": "Google Books Link", "snapshot": false, "mimeType": "text/html", "url": url]
                let date = Date(timeIntervalSince1970: 1_700_000_000)
                guard let response = ItemResponse(translatorLinkAttachment: data, parentKey: "AAAAAAAA", libraryId: libraryId, date: date) else {
                    fail("link attachment not created")
                    return
                }

                expect(response.rawType).to(equal(ItemTypes.attachment))
                expect(response.parentKey).to(equal("AAAAAAAA"))
                expect(response.library.libraryId).to(equal(libraryId))
                expect(response.collectionKeys).to(beEmpty())
                expect(response.fields[KeyBaseKeyPair(key: FieldKeys.Item.Attachment.linkMode, baseKey: nil)]).to(equal(LinkMode.linkedUrl.rawValue))
                expect(response.fields[KeyBaseKeyPair(key: FieldKeys.Item.Attachment.title, baseKey: nil)]).to(equal("Google Books Link"))
                expect(response.fields[KeyBaseKeyPair(key: FieldKeys.Item.Attachment.url, baseKey: nil)]).to(equal(url))
                expect(response.fields[KeyBaseKeyPair(key: FieldKeys.Item.Attachment.contentType, baseKey: nil)]).to(equal("text/html"))
                expect(response.fields[KeyBaseKeyPair(key: FieldKeys.Item.accessDate, baseKey: nil)]).to(equal(Formatter.iso8601.string(from: date)))
            }

            it("falls back to title from URL") {
                let root = ItemResponse(translatorLinkAttachment: ["snapshot": false, "url": "https://example.com/"], parentKey: "AAAAAAAA", libraryId: libraryId)
                expect(root?.fields[KeyBaseKeyPair(key: FieldKeys.Item.Attachment.title, baseKey: nil)]).to(equal("example.com"))
                let page = ItemResponse(translatorLinkAttachment: ["snapshot": false, "title": "", "url": "https://example.com/path/page.html"], parentKey: "AAAAAAAA", libraryId: libraryId)
                expect(page?.fields[KeyBaseKeyPair(key: FieldKeys.Item.Attachment.title, baseKey: nil)]).to(equal("page.html"))
                expect(page?.fields[KeyBaseKeyPair(key: FieldKeys.Item.Attachment.contentType, baseKey: nil)]).to(beNil())
            }

            it("is not created for non-link or non-HTTP attachments") {
                expect(ItemResponse(translatorLinkAttachment: ["mimeType": "application/pdf", "url": url], parentKey: "AAAAAAAA", libraryId: libraryId)).to(beNil())
                expect(ItemResponse(translatorLinkAttachment: ["snapshot": false, "url": "file:///etc/passwd"], parentKey: "AAAAAAAA", libraryId: libraryId)).to(beNil())
                expect(ItemResponse(translatorLinkAttachment: ["snapshot": false], parentKey: "AAAAAAAA", libraryId: libraryId)).to(beNil())
            }
        }
    }
}
