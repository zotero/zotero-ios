//
//  CustomURLControllerSpec.swift
//  ZoteroTests
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

@testable import Zotero

import Nimble
import Quick
import RealmSwift

final class CustomURLControllerSpec: QuickSpec {
    override class func spec() {
        describe("custom URL controller") {
            // Realm keeps an in-memory database only while an instance is open.
            var realm: Realm!
            var dbStorage: RealmDbStorage!
            var controller: CustomURLController!

            beforeEach {
                let config = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
                realm = try! Realm(configuration: config)
                dbStorage = RealmDbStorage(config: config)
                controller = CustomURLController(dbStorage: dbStorage, fileStorage: TestControllers.fileStorage)

                try! realm.write {
                    let paper = createItem(key: "PAPER222", type: "journalArticle", parent: nil)
                    let collection = RCollection()
                    collection.key = "COLLECT2"
                    collection.name = "Thesis"
                    collection.customLibraryKey = .myLibrary
                    realm.add(collection)
                    createAttachment(key: "PDF22222", contentType: "application/pdf", linkMode: .importedFile, parent: paper)
                    createAttachment(key: "MISSPDF2", contentType: "application/pdf", linkMode: .importedFile, isUploaded: false, parent: paper)
                    createAttachment(key: "EPUB2222", contentType: "application/epub+zip", linkMode: .importedFile, parent: nil)
                    createAttachment(key: "IMAGE222", contentType: "image/png", linkMode: .importedFile, parent: paper)
                    createAttachment(key: "LINK2222", contentType: "text/html", linkMode: .linkedUrl, parent: paper)
                }
            }

            func createItem(key: String, type: String, parent: RItem?, fields: [String: String] = [:]) -> RItem {
                let item = RItem()
                item.key = key
                item.rawType = type
                item.customLibraryKey = .myLibrary
                item.parent = parent
                for (key, value) in fields {
                    let field = RItemField()
                    field.key = key
                    field.value = value
                    item.fields.append(field)
                }
                realm.add(item)
                return item
            }

            func createAttachment(key: String, contentType: String, linkMode: LinkMode, isUploaded: Bool = true, parent: RItem?) {
                let item = createItem(key: key, type: ItemTypes.attachment, parent: parent, fields: [
                    FieldKeys.Item.Attachment.linkMode: linkMode.rawValue,
                    FieldKeys.Item.Attachment.contentType: contentType,
                    FieldKeys.Item.Attachment.filename: "\(key).\(contentType.extensionFromMimeType ?? "bin")",
                    FieldKeys.Item.Attachment.url: "https://example.com/\(key)"
                ])
                guard isUploaded else { return }
                let link = RLink()
                link.type = LinkType.enclosure.rawValue
                item.links.append(link)
            }

            func describe(_ kind: CustomURLController.Kind?) -> String? {
                switch kind {
                case .itemDetail(let key, let libraryId, let childKey):
                    return "detail \(libraryId == .custom(.myLibrary)) \(key) \(childKey ?? "-")"

                case .itemReader(.pdf(_, let key, let parentKey, _, let page, let annotation, _), _, _):
                    return "pdf \(key) \(parentKey ?? "-") \(page.flatMap(String.init) ?? "-") \(annotation ?? "-")"

                case .itemReader(.epub(_, let key, let parentKey, _, let annotation), _, _):
                    return "epub \(key) \(parentKey ?? "-") \(annotation ?? "-")"

                case .itemReader:
                    return "other"

                case .note(.note(_, let key, let text, _, let parentTitleData, let title), let parentKey):
                    return "note \(key) \(parentKey ?? "-") \(parentTitleData?.type ?? "-") \(title) \(text)"

                case .note:
                    return "other"

                case .items(let collectionId, let libraryId, let searchTerm):
                    return "items \(libraryId == .custom(.myLibrary)) \(collectionId == .custom(.all) ? "all" : collectionId.key ?? "-") \(searchTerm ?? "-")"

                case .identifierLookup:
                    return "lookup"

                case .none:
                    return nil
                }
            }

            func process(_ url: String) -> String? {
                return describe(controller.process(url: URL(string: url)!))
            }

            it("opens notes") {
                try! realm.write {
                    let paper = realm.objects(RItem.self).filter(.key("PAPER222")).first
                    createItem(key: "NOTE2222", type: ItemTypes.note, parent: paper, fields: [FieldKeys.Item.note: "<p>Idea</p>"]).set(title: "Idea")
                    createItem(key: "ALONE222", type: ItemTypes.note, parent: nil).set(title: "Alone")
                }
                expect(describe(controller.note(key: "NOTE2222", libraryId: .custom(.myLibrary)))).to(equal("note NOTE2222 PAPER222 journalArticle Idea <p>Idea</p>"))
                expect(describe(controller.note(key: "ALONE222", libraryId: .custom(.myLibrary)))).to(equal("note ALONE222 - - Alone "))
                expect(describe(controller.note(key: "PAPER222", libraryId: .custom(.myLibrary)))).to(beNil())
                expect(describe(controller.note(key: "MISSING2", libraryId: .custom(.myLibrary)))).to(beNil())
            }

            it("selects items") {
                expect(process("zotero://select/library/items/PAPER222")).to(equal("detail true PAPER222 PAPER222"))
                expect(process("zotero://select/library/items/PDF22222")).to(equal("detail true PAPER222 PDF22222"))
                expect(process("zotero://select/library/items/MISSING2")).to(beNil())
            }

            it("opens attachments in a reader") {
                expect(process("zotero://open-pdf/library/items/PDF22222")).to(equal("pdf PDF22222 PAPER222 - -"))
                expect(process("zotero://open-pdf/library/items/PDF22222?page=3&annotation=ANN22222")).to(equal("pdf PDF22222 PAPER222 2 ANN22222"))
                expect(process("zotero://open-pdf/library/items/EPUB2222?annotation=ANN22222")).to(equal("epub EPUB2222 - ANN22222"))
                expect(process("zotero://open-pdf/library/items/MISSPDF2")).to(beNil())
                expect(process("zotero://open-pdf/library/items/IMAGE222")).to(beNil())
                expect(process("zotero://open-pdf/library/items/PAPER222")).to(beNil())
            }

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL
            it("opens attachments for intents") {
                func attachment(_ key: String, page: Int? = nil, annotation: String? = nil) -> String? {
                    return describe(controller.attachment(LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: key), page: page, annotation: annotation))
                }

                expect(attachment("PDF22222")).to(equal("pdf PDF22222 PAPER222 - -"))
                expect(attachment("PDF22222", page: 3)).to(equal("pdf PDF22222 PAPER222 2 -"))
                expect(attachment("PDF22222", page: 0)).to(equal("pdf PDF22222 PAPER222 - -"))
                expect(attachment("PDF22222", annotation: "ANN22222")).to(equal("pdf PDF22222 PAPER222 - ANN22222"))
                expect(attachment("MISSPDF2")).to(equal("detail true PAPER222 MISSPDF2"))
                expect(attachment("IMAGE222")).to(equal("detail true PAPER222 IMAGE222"))
                expect(attachment("LINK2222")).to(equal("detail true PAPER222 LINK2222"))
                expect(attachment("MISSING2")).to(beNil())
            }

            it("shows collections and search for intents") {
                func collection(_ key: String) -> String? {
                    return describe(controller.collection(LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: key)))
                }

                expect(collection("COLLECT2")).to(equal("items true COLLECT2 -"))
                expect(collection("MISSING2")).to(beNil())
                expect(describe(controller.search(for: " neural networks\n"))).to(equal("items true all neural networks"))
            }
#endif
        }
    }
}
