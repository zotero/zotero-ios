//
//  ZoteroItemQuerySpec.swift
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

final class ZoteroItemQuerySpec: QuickSpec {
    override class func spec() {
        describe("an item query") {
            // Realm keeps an in-memory database only while an instance is open.
            var realm: Realm!
            var dbStorage: RealmDbStorage!

            beforeEach {
                let config = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
                realm = try! Realm(configuration: config)
                dbStorage = RealmDbStorage(config: config)

                try! realm.write {
                    let attention = createItem(key: "AAAAAAAA", title: "<i>Attention</i> Is All You Need", creators: [("Ashish", "Vaswani"), ("Noam", "Shazeer")], year: 2017, added: 1)
                    addTag("To-Read", to: attention)
                    let file = createItem(key: "BBBBBBBB", type: ItemTypes.attachment, title: "PDF", added: 1)
                    file.parent = attention
                    file.fileDownloaded = true

                    let cafe = createItem(key: "CCCCCCCC", type: "book", title: "Café Culture", creators: [("Jürgen", "Müller"), ("Noam", "Smith")], year: 2020, added: 2)
                    let note = createItem(key: "DDDDDDDD", type: ItemTypes.note, title: "Note", added: 2)
                    note.parent = cafe
                    addTag("nested", to: note)

                    _ = createItem(key: "EEEEEEEE", type: "webpage", title: "Undated", added: 3)
                    createItem(key: "FFFFFFFF", title: "Trashed attention", added: 4).trash = true
                    createItem(key: "GGGGGGGG", title: "Deleted attention", added: 5).deleted = true
                    let groupItem = createItem(key: "HHHHHHHH", title: "Group attention", creators: [("Ashish", "Vaswani")], year: 2017, added: 6)
                    groupItem.customLibraryKey = nil
                    groupItem.groupKey = 1
                }
            }

            func createItem(key: String, type: String = "journalArticle", title: String, creators: [(String, String)] = [], year: Int? = nil, added: TimeInterval) -> RItem {
                let item = RItem()
                item.key = key
                item.rawType = type
                item.localizedType = type
                item.customLibraryKey = .myLibrary
                item.displayTitle = title
                item.sortTitle = RItem.sortTitle(from: title)
                item.dateAdded = Date(timeIntervalSince1970: added)
                item.dateModified = Date(timeIntervalSince1970: added)
                item.parsedYear = year ?? 0
                item.hasParsedYear = year != nil
                for (index, name) in creators.enumerated() {
                    let creator = RCreator()
                    creator.firstName = name.0
                    creator.lastName = name.1
                    creator.orderId = index
                    creator.primary = true
                    item.creators.append(creator)
                }
                realm.add(item)
                item.updateCreatorSummary()
                return item
            }

            func addTag(_ name: String, to item: RItem) {
                let tag = RTypedTag()
                tag.tag = RTag.create(name: name, libraryId: .custom(.myLibrary))
                tag.item = item
                realm.add(tag)
            }

            func keys(matching predicate: NSPredicate) -> [String] {
                let request = ReadItemsDbRequest(collectionId: .custom(.all), libraryId: .custom(.myLibrary), sortType: .default)
                return try! dbStorage.perform(request: request, on: .main).filter(predicate).map(\.key)
            }

            it("filters by title") {
                expect(keys(matching: .itemTitle(contains: "attention"))).to(equal(["AAAAAAAA"]))
                expect(keys(matching: .itemTitle(contains: "CAFE"))).to(equal(["CCCCCCCC"]))
                expect(keys(matching: .itemTitle(equalTo: "attention is all you need"))).to(equal(["AAAAAAAA"]))
                expect(keys(matching: .itemTitle(equalTo: "attention"))).to(beEmpty())
            }

            it("filters by creator") {
                expect(keys(matching: .itemCreator(matching: "vaswani"))).to(equal(["AAAAAAAA"]))
                expect(keys(matching: .itemCreator(matching: "Ashish Vaswani"))).to(equal(["AAAAAAAA"]))
                expect(keys(matching: .itemCreator(matching: "Muller"))).to(equal(["CCCCCCCC"]))
                expect(keys(matching: .itemCreator(matching: "Noam"))).to(equal(["AAAAAAAA", "CCCCCCCC"]))
            }

            it("matches all words of a name with the same creator") {
                expect(keys(matching: .itemCreator(matching: "Ashish Shazeer"))).to(beEmpty())
                expect(keys(matching: .itemCreator(matching: " "))).to(beEmpty())
            }

            it("filters by year") {
                expect(keys(matching: .itemYear(2017))).to(equal(["AAAAAAAA"]))
                expect(keys(matching: .itemYear(nil))).to(equal(["EEEEEEEE"]))
                expect(keys(matching: .itemYear(from: 2018, to: nil))).to(equal(["CCCCCCCC"]))
                expect(keys(matching: .itemYear(from: nil, to: 2020))).to(equal(["AAAAAAAA", "CCCCCCCC"]))
            }

            it("filters by tag of an item or its children") {
                expect(keys(matching: .itemTag(named: "to-read"))).to(equal(["AAAAAAAA"]))
                expect(keys(matching: .itemTag(named: "nested"))).to(equal(["CCCCCCCC"]))
                expect(keys(matching: .itemTag(named: "read"))).to(beEmpty())
            }

            it("filters by downloaded file") {
                expect(keys(matching: .itemHasDownloadedFile)).to(equal(["AAAAAAAA"]))
                expect(keys(matching: NSCompoundPredicate(notPredicateWithSubpredicate: .itemHasDownloadedFile))).to(equal(["CCCCCCCC", "EEEEEEEE"]))
            }

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL
            func read<Value>(_ action: (DbCoordinator) throws -> Value) -> Value {
                var value: Value!
                try! dbStorage.perform(on: .main) { value = try action($0) }
                return value
            }

            it("creates entities only from items in My Library") {
                let items = read { try ZoteroItemQuery.items(in: $0) }
                expect(items.map(\.id.key)).to(equal(["AAAAAAAA", "CCCCCCCC", "EEEEEEEE"]))

                let item = items[0]
                expect(item.id.entityIdentifierString).to(equal("myLibrary:AAAAAAAA"))
                expect(item.title).to(equal("Attention Is All You Need"))
                expect(item.creators).to(equal(["Ashish Vaswani", "Noam Shazeer"]))
                expect(item.year).to(equal(2017))
                expect(item.itemType.id).to(equal("journalArticle"))
                expect(item.tags).to(equal(["To-Read"]))
                expect(item.isDownloaded).to(beTrue())
                expect(items[2].year).to(beNil())
                expect(items[2].isDownloaded).to(beFalse())
            }

            it("sorts and limits items") {
                let sortType = ItemsSortType(field: .dateAdded, ascending: false)
                expect(read { try ZoteroItemQuery.items(sortType: sortType, limit: 2, in: $0) }.map(\.id.key)).to(equal(["EEEEEEEE", "CCCCCCCC"]))
                expect(read { try ZoteroItemQuery.items(limit: 0, in: $0) }).to(beEmpty())
                expect(read { try ZoteroItemQuery.items(limit: -1, in: $0) }).to(beEmpty())
            }

            it("never returns more items than the maximum") {
                try! realm.write {
                    for index in 0..<ZoteroItemQuery.maxCount {
                        _ = createItem(key: "X\(index)", title: "Item \(index)", added: 0)
                    }
                }
                expect(read { try ZoteroItemQuery.items(in: $0) }.count).to(equal(ZoteroItemQuery.maxCount))
                expect(read { try ZoteroItemQuery.items(limit: .max, in: $0) }.count).to(equal(ZoteroItemQuery.maxCount))
            }

            it("searches by words from different fields") {
                expect(read { try ZoteroItemQuery.items(searchText: "Vaswani attention", in: $0) }.map(\.id.key)).to(equal(["AAAAAAAA"]))
            }

            it("resolves only identifiers of available items") {
                let identifiers = ["AAAAAAAA", "BBBBBBBB", "FFFFFFFF", "GGGGGGGG", "HHHHHHHH", "ZZZZZZZZ"].map({ LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: $0) })
                    + [LibraryObjectIdentifier(libraryId: .group(1), key: "HHHHHHHH"), LibraryObjectIdentifier(libraryId: .group(1), key: "CCCCCCCC")]
                let labels = read { try ZoteroItemQuery.items(for: identifiers, transform: ZoteroItemEntity.Label.init, in: $0) }
                expect(labels.keys.map(\.description)).to(equal(["myLibrary:AAAAAAAA"]))
                expect(labels.values.first?.title).to(equal("Attention Is All You Need"))
                expect(labels.values.first?.subtitle).to(contain("Vaswani"))
                expect(labels.values.first?.subtitle).to(contain("2017"))
            }
#endif
        }
    }
}
