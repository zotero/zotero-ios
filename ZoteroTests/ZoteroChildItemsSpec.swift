//
//  ZoteroChildItemsSpec.swift
//  ZoteroTests
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import CoreTransferable
import Foundation
import UniformTypeIdentifiers

@testable import Zotero

import Nimble
import Quick
import RealmSwift

final class ZoteroChildItemsSpec: QuickSpec {
    override class func spec() {
        describe("html to plain text") {
            it("keeps blocks on separate lines") {
                expect("<div><h1>Title</h1>\n<p>First <b>bold</b> &amp; <i>italic</i></p>\n<p>Second<br/>line</p></div>".plainTextFromHtml).to(equal("Title\nFirst bold & italic\nSecond\nline"))
                expect("".plainTextFromHtml).to(equal(""))
            }
        }

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL
        describe("child items") {
            typealias FieldKey = FieldKeys.Item
            // Realm keeps an in-memory database only while an instance is open.
            var realm: Realm!
            var dbStorage: RealmDbStorage!

            beforeEach {
                let config = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
                realm = try! Realm(configuration: config)
                dbStorage = RealmDbStorage(config: config)

                try! realm.write {
                    let paper = createItem(key: "PAPER222", type: "journalArticle", title: "Paper")
                    let trashedPaper = createItem(key: "TRASHED2", type: "journalArticle", title: "Trashed paper")
                    trashedPaper.trash = true

                    let pdf = createAttachment(key: "PDF22222", title: "Full text", contentType: "application/pdf", parent: paper)
                    pdf.fileDownloaded = true
                    createAttachment(key: "SNAPSHOT", title: "Snapshot", contentType: "text/html", linkMode: .importedUrl, parent: paper)
                    createAttachment(key: "LINK2222", title: "Link", contentType: "text/html", linkMode: .linkedUrl, parent: nil)
                    createAttachment(key: "ZIP22222", title: "Archive", contentType: "application/zip", parent: nil)
                    createAttachment(key: "EMBEDDED", title: "Embedded", contentType: "image/png", linkMode: .embeddedImage, parent: paper)
                    let trashedPdf = createAttachment(key: "TPDF2222", title: "In trash", contentType: "application/pdf", parent: trashedPaper)
                    let groupPdf = createAttachment(key: "GROUPPDF", title: "Group", contentType: "application/pdf", parent: nil)
                    groupPdf.customLibraryKey = nil
                    groupPdf.groupKey = 1

                    createNote(key: "NOTE2222", html: "<p>First idea</p><p>Second idea</p>", parent: paper)
                    createNote(key: "ALONE222", html: "<p>Standalone</p>", parent: nil)
                    createNote(key: "TNOTE222", html: "<p>In trash</p>", parent: trashedPaper)

                    createAnnotation(key: "ANN33333", type: .highlight, text: "Third <i>quote</i>", color: "#ffd400", page: "10", sortIndex: "00009|000000|00000", parent: pdf)
                    let first = createAnnotation(key: "ANN11111", type: .highlight, text: "First quote", comment: "Check this", color: "#FFD400", page: "1", sortIndex: "00000|000000|00000", parent: pdf)
                    let tag = RTypedTag()
                    tag.tag = RTag.create(name: "important", libraryId: .custom(.myLibrary))
                    tag.item = first
                    realm.add(tag)
                    createAnnotation(key: "ANN22222", type: .ink, color: "#123456", page: "2", sortIndex: "00001|000000|00000", parent: pdf)
                    createAnnotation(key: "TANN2222", type: .highlight, text: "In trash", color: "#ffd400", page: "1", sortIndex: "00000|000000|00000", parent: trashedPdf)
                }
            }

            func createItem(key: String, type: String, title: String, parent: RItem? = nil, fields: [String: String] = [:]) -> RItem {
                let item = RItem()
                item.key = key
                item.rawType = type
                item.localizedType = type
                item.customLibraryKey = .myLibrary
                item.set(title: title)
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

            @discardableResult
            func createAttachment(key: String, title: String, contentType: String, linkMode: LinkMode = .importedFile, parent: RItem?) -> RItem {
                let ext = contentType.extensionFromMimeType ?? "bin"
                let fields = [
                    FieldKey.Attachment.linkMode: linkMode.rawValue,
                    FieldKey.Attachment.contentType: contentType,
                    FieldKey.Attachment.filename: "\(key).\(ext)",
                    FieldKey.Attachment.url: "https://example.com/\(key)"
                ]
                return createItem(key: key, type: ItemTypes.attachment, title: title, parent: parent, fields: fields)
            }

            func createNote(key: String, html: String, parent: RItem?) {
                let note = createItem(key: key, type: ItemTypes.note, title: NotePreviewGenerator.preview(from: html) ?? "", parent: parent, fields: [FieldKey.note: html])
                note.htmlFreeContent = html.strippedHtmlTags
            }

            @discardableResult
            func createAnnotation(key: String, type: AnnotationType, text: String = "", comment: String? = nil, color: String, page: String, sortIndex: String, parent: RItem) -> RItem {
                let fields = [FieldKey.Annotation.text: text, FieldKey.Annotation.color: color, FieldKey.Annotation.pageLabel: page]
                let annotation = createItem(key: key, type: ItemTypes.annotation, title: "", parent: parent, fields: fields)
                annotation.annotationType = type.rawValue
                annotation.annotationSortIndex = sortIndex
                annotation.htmlFreeContent = comment
                return annotation
            }

            func read<Value>(_ action: (DbCoordinator) throws -> Value) -> Value {
                var value: Value!
                try! dbStorage.perform(on: .main) { value = try action($0) }
                return value
            }

            func fingerprints(of kind: IndexedContent.Kind) -> [String: Int] {
                return read { try IndexedContent.fingerprints(of: kind, in: $0) }
            }

            func attachments(_ predicate: NSPredicate? = nil) -> [String] {
                return read { try ZoteroAttachmentQuery.entities(predicate: predicate, in: $0) }.map(\.id.key)
            }

            func annotations(_ predicate: NSPredicate? = nil) -> [String] {
                return read { try ZoteroAnnotationQuery.entities(predicate: predicate, in: $0) }.map(\.id.key)
            }

            it("reads attachments") {
                let entities = read { try ZoteroAttachmentQuery.entities(in: $0) }
                expect(entities.map(\.id.key)).to(equal(["ZIP22222", "PDF22222", "LINK2222", "SNAPSHOT"]))
                expect(entities.map(\.type)).to(equal([.other, .pdf, .link, .snapshot]))
                expect(entities.map(\.isDownloaded)).to(equal([false, true, false, false]))
                expect(entities.map(\.item?.id.key)).to(equal([nil, "PAPER222", nil, "PAPER222"]))
                expect(entities[1].label.subtitle).to(equal("Paper"))
                expect(entities[2].url).to(equal(URL(string: "https://example.com/LINK2222")))
            }

            it("filters attachments") {
                for type in ZoteroAttachmentType.allCases {
                    let expected: [ZoteroAttachmentType: [String]] = [.pdf: ["PDF22222"], .snapshot: ["SNAPSHOT"], .link: ["LINK2222"], .other: ["ZIP22222"]]
                    expect(attachments(type.predicate)).to(equal(expected[type] ?? []))
                }
                expect(attachments(.item(descendantOf: "PAPER222"))).to(equal(["PDF22222", "SNAPSHOT"]))
                expect(attachments(ZoteroChildItems.searchPredicate(for: "paper text"))).to(equal(["PDF22222"]))
            }

            it("reads and filters notes") {
                let entities = read { try ZoteroNoteQuery.entities(in: $0) }
                expect(entities.map(\.id.key)).to(equal(["NOTE2222", "ALONE222"]))
                expect(entities[0].text).to(equal("First idea\nSecond idea"))
                expect(entities[0].item?.id.key).to(equal("PAPER222"))
                expect(entities[1].item).to(beNil())
                expect(read { try ZoteroNoteQuery.entities(predicate: ZoteroChildItems.searchPredicate(for: "second"), in: $0) }.map(\.id.key)).to(equal(["NOTE2222"]))
            }

            it("reads annotations in document order") {
                let entities = read { try ZoteroAnnotationQuery.entities(in: $0) }
                expect(entities.map(\.id.key)).to(equal(["ANN11111", "ANN22222", "ANN33333"]))
                expect(entities.map(\.text)).to(equal(["First quote", "", "Third quote"]))
                expect(entities.map(\.comment)).to(equal(["Check this", "", ""]))
                expect(entities.map(\.type)).to(equal([.highlight, .ink, .highlight]))
                expect(entities.map(\.color)).to(equal([.yellow, nil, .yellow]))
                expect(entities.map(\.page)).to(equal(["1", "2", "10"]))
                expect(entities.map(\.item?.id.key)).to(equal(["PAPER222", "PAPER222", "PAPER222"]))
                expect(entities[0].tags.map(\.name)).to(equal(["important"]))
            }

            it("filters annotations") {
                expect(annotations(.itemField(FieldKey.Annotation.color, equalTo: ZoteroAnnotationColor.yellow.rawValue))).to(equal(["ANN11111", "ANN33333"]))
                expect(annotations(.itemField(FieldKey.Annotation.pageLabel, equalTo: "1"))).to(equal(["ANN11111"]))
                expect(annotations(.itemField(FieldKey.Annotation.text, contains: "QUOTE"))).to(equal(["ANN11111", "ANN33333"]))
                expect(annotations(.item(descendantOf: "PAPER222"))).to(haveCount(3))
                expect(annotations(.item(descendantOf: "PDF22222"))).to(haveCount(3))
                expect(annotations(.item(descendantOf: "SNAPSHOT"))).to(beEmpty())
                expect(annotations(.itemTag(named: "important"))).to(equal(["ANN11111"]))
                expect(annotations(ZoteroChildItems.searchPredicate(for: "check first"))).to(equal(["ANN11111"]))
            }

            it("limits results") {
                expect(read { try ZoteroAnnotationQuery.entities(limit: 2, in: $0) }).to(haveCount(2))
                expect(read { try ZoteroAnnotationQuery.entities(limit: -1, in: $0) }).to(beEmpty())
            }

            it("resolves only identifiers of available items of the same type") {
                let identifiers = ["PDF22222", "TPDF2222", "GROUPPDF", "EMBEDDED", "NOTE2222"].map({ LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: $0) })
                let labels = read { try ZoteroChildItems.values(type: ItemTypes.attachment, for: identifiers, in: $0, transform: ZoteroAttachmentEntity.Label.init) }
                expect(labels.keys.map(\.key)).to(equal(["PDF22222"]))
            }

            it("picks content for Spotlight index") {
                try! realm.write {
                    let pdf = realm.objects(RItem.self).filter(.key("PDF22222")).first!
                    createAnnotation(key: "COMMENT2", type: .note, comment: "Only comment", color: "#ffd400", page: "2", sortIndex: "00001|000000|00001", parent: pdf)
                    let ink = createAnnotation(key: "TAGGED22", type: .ink, color: "#ffd400", page: "2", sortIndex: "00001|000000|00002", parent: pdf)
                    let tag = RTypedTag()
                    tag.tag = RTag.create(name: "figure", libraryId: .custom(.myLibrary))
                    tag.item = ink
                    realm.add(tag)
                }
                expect(Set(fingerprints(of: .item).keys)).to(equal(["PAPER222", "ZIP22222", "LINK2222"]))
                expect(Set(fingerprints(of: .note).keys)).to(equal(["NOTE2222", "ALONE222"]))
                let annotations = Set(fingerprints(of: .annotation).keys)
                expect(annotations).to(equal(["ANN11111", "ANN33333", "COMMENT2", "TAGGED22"]))
                expect(Set(read { try IndexedContent.annotations(for: annotations, in: $0) }.map(\.id.key))).to(equal(annotations))
            }

            it("finds changes for Spotlight index") {
                var manifest = SpotlightIndexManifest(version: 1, userId: 1)
                func difference(of kind: IndexedContent.Kind) -> SpotlightIndexManifest.Difference {
                    let current = fingerprints(of: kind)
                    let difference = manifest.difference(from: current, of: kind)
                    manifest.setIndexed(difference.updated, of: kind, fingerprints: current)
                    manifest.remove(difference.removed, of: kind)
                    return difference
                }
                func edit(_ key: String, _ action: (RItem) -> Void) {
                    try! realm.write { action(realm.objects(RItem.self).filter(.key(key)).first!) }
                }
                let unchanged = SpotlightIndexManifest.Difference(updated: [], removed: [])

                expect(difference(of: .item)).to(equal(.init(updated: ["PAPER222", "ZIP22222", "LINK2222"], removed: [])))
                expect(difference(of: .note).updated).to(equal(["NOTE2222", "ALONE222"]))
                expect(difference(of: .annotation).updated).to(equal(["ANN11111", "ANN33333"]))
                IndexedContent.Kind.allCases.forEach({ expect(difference(of: $0)).to(equal(unchanged)) })

                edit("PAPER222") { $0.version += 1 }
                expect(difference(of: .item).updated).to(equal(["PAPER222"]))
                edit("PAPER222") { $0.changes.append(RObjectChange.create(changes: RItemChanges.fields)) }
                expect(difference(of: .item).updated).to(equal(["PAPER222"]))
                edit("PAPER222") { $0.changes.append(RObjectChange.create(changes: RItemChanges.fields)) }
                expect(difference(of: .item).updated).to(equal(["PAPER222"]))
                edit("PAPER222") { $0.effectiveLastRead = Date() }
                expect(difference(of: .item).updated).to(equal(["PAPER222"]))
                expect(difference(of: .note)).to(equal(unchanged))

                // Children show the title of their parent.
                edit("PAPER222") { $0.set(title: "Renamed") }
                expect(difference(of: .note).updated).to(equal(["NOTE2222"]))
                expect(difference(of: .annotation).updated).to(equal(["ANN11111", "ANN33333"]))

                edit("PAPER222") { $0.trash = true }
                expect(difference(of: .item)).to(equal(.init(updated: [], removed: ["PAPER222"])))
                expect(difference(of: .note)).to(equal(.init(updated: [], removed: ["NOTE2222"])))
                expect(difference(of: .annotation)).to(equal(.init(updated: [], removed: ["ANN11111", "ANN33333"])))
                edit("PAPER222") { $0.trash = false }
                expect(difference(of: .item)).to(equal(.init(updated: ["PAPER222"], removed: [])))
            }

            it("indexes requested and interrupted objects again") {
                let current = ["A": 1, "B": 2]
                var manifest = SpotlightIndexManifest(version: 1, userId: 1)
                manifest.setIndexed(current.keys, of: .item, fingerprints: current)
                manifest.setPending(["B", "DELETED"], of: .item)
                expect(manifest.difference(from: current, of: .item)).to(equal(.init(updated: ["B"], removed: ["DELETED"])))
                manifest.setAllPending(of: .item)
                expect(manifest.difference(from: current, of: .item)).to(equal(.init(updated: ["A", "B"], removed: ["DELETED"])))

                let file = Files.temporaryFile(ext: "plist")
                expect(SpotlightIndexManifest.load(from: file)).to(beNil())
                try! manifest.save(to: file)
                expect(SpotlightIndexManifest.load(from: file)).to(equal(manifest))
                try! FileManager.default.removeItem(at: file.createUrl())
            }

            it("describes content for Spotlight index") {
                guard #available(iOS 18.0, *) else { return }
                try! realm.write {
                    let paper = realm.objects(RItem.self).filter(.key("PAPER222")).first!
                    for (key, value) in [FieldKey.abstract: "We study graphs.", FieldKey.doi: "10.1000/182"] {
                        let field = RItemField()
                        field.key = key
                        field.value = value
                        paper.fields.append(field)
                    }
                    paper.publicationTitle = "Journal of Graphs"
                    paper.effectiveLastRead = Date(timeIntervalSince1970: 1000)
                    let creator = RCreator()
                    creator.firstName = "Ada"
                    creator.lastName = "Lovelace"
                    creator.rawType = "author"
                    creator.primary = true
                    paper.creators.append(creator)
                }
                let ids: Set = ["PAPER222", "NOTE2222", "ANN11111"]

                let paper = read { try IndexedContent.items(for: ids, in: $0) }[0].attributeSet
                expect(paper.textContent).to(equal("We study graphs."))
                expect(paper.keywords).to(equal(["10.1000/182"]))
                expect(paper.authors?.map(\.displayName)).to(equal(["Ada Lovelace"]))
                expect(paper.containerTitle).to(equal("Journal of Graphs"))
                expect(paper.lastUsedDate).to(equal(Date(timeIntervalSince1970: 1000)))

                let note = read { try IndexedContent.notes(for: ids, in: $0) }[0].attributeSet
                expect(note.textContent).to(equal("First idea\nSecond idea"))
                expect(note.containerTitle).to(equal("Paper"))

                let annotation = read { try IndexedContent.annotations(for: ids, in: $0) }[0].attributeSet
                expect(annotation.textContent).to(equal("First quote\nCheck this"))
                expect(annotation.keywords).to(equal(["important"]))
                expect(annotation.containerTitle).to(equal("Paper"))
            }

            it("exports file of a downloaded attachment") {
                let entity = read { try ZoteroAttachmentQuery.entities(predicate: ZoteroAttachmentType.pdf.predicate, in: $0) }[0]
                let url = Files.attachmentFile(in: .custom(.myLibrary), key: "PDF22222", filename: "PDF22222.pdf", contentType: "application/pdf").createUrl()
                let data = Data("content".utf8)
                try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

                let provider = NSItemProvider()
                provider.register(entity)
                expect(provider.registeredTypeIdentifiers).to(equal([UTType.pdf.identifier]))

                func load() -> Data? {
                    nonisolated(unsafe) var loaded: Data?
                    waitUntil(timeout: .seconds(5)) { done in
                        _ = provider.loadDataRepresentation(for: .pdf) { data, _ in
                            loaded = data
                            done()
                        }
                    }
                    return loaded
                }

                expect(load()).to(beNil())
                try! data.write(to: url)
                expect(load()).to(equal(data))
            }
        }
#endif
    }
}
