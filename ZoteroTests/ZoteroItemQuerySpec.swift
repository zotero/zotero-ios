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

                    createCollection(key: "THESIS22", name: "Thesis", items: [attention])
                    createCollection(key: "NESTED22", name: "Papers", parentKey: "THESIS22", items: [cafe])
                    createCollection(key: "PAPERS22", name: "Papers", items: [])
                    createCollection(key: "TRASHED2", name: "Trashed", items: [attention]).trash = true
                    let groupCollection = createCollection(key: "GROUP222", name: "Group", items: [])
                    groupCollection.customLibraryKey = nil
                    groupCollection.groupKey = 1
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

            @discardableResult
            func createCollection(key: String, name: String, parentKey: String? = nil, items: [RItem]) -> RCollection {
                let collection = RCollection()
                collection.key = key
                collection.name = name
                collection.updateSortName()
                collection.parentKey = parentKey
                collection.customLibraryKey = .myLibrary
                collection.items.append(objectsIn: items)
                realm.add(collection)
                return collection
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
                expect(keys(matching: .itemTag(named: "To-Read"))).to(equal(["AAAAAAAA"]))
                expect(keys(matching: .itemTag(named: "nested"))).to(equal(["CCCCCCCC"]))
                expect(keys(matching: .itemTag(named: "to-read"))).to(beEmpty())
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
                expect(item.tags.map(\.name)).to(equal(["To-Read"]))
                expect(item.collections.map(\.id.key)).to(equal(["THESIS22"]))
                expect(item.isDownloaded).to(beTrue())
                expect(items[2].year).to(beNil())
                expect(items[2].isDownloaded).to(beFalse())
            }

            it("filters by collection the same way as items list") {
                let original = Defaults.shared.showSubcollectionItems
                defer { Defaults.shared.showSubcollectionItems = original }
                let filters: [ZoteroItemQuery.Filter] = [.collection(key: "THESIS22")]

                Defaults.shared.showSubcollectionItems = false
                expect(read { try ZoteroItemQuery.items(filters: filters, in: $0) }.map(\.id.key)).to(equal(["AAAAAAAA"]))
                Defaults.shared.showSubcollectionItems = true
                expect(read { try ZoteroItemQuery.items(filters: filters, in: $0) }.map(\.id.key)).to(equal(["AAAAAAAA", "CCCCCCCC"]))
            }

            it("combines filters") {
                let filters: [ZoteroItemQuery.Filter] = [.collection(key: "NESTED22"), .predicate(.itemYear(2017))]
                expect(read { try ZoteroItemQuery.items(filters: filters, matchAll: true, in: $0) }).to(beEmpty())
                expect(read { try ZoteroItemQuery.items(filters: filters, matchAll: false, in: $0) }.map(\.id.key)).to(equal(["AAAAAAAA", "CCCCCCCC"]))
            }

            it("lists collections with their parents") {
                let collections = read { try ZoteroCollectionQuery.collections(in: $0) }
                expect(Set(collections.map(\.id.key))).to(equal(["THESIS22", "NESTED22", "PAPERS22"]))
                expect(collections.map(\.name)).to(equal(["Papers", "Papers", "Thesis"]))
                expect(collections.first(where: { $0.id.key == "NESTED22" })?.parentNames).to(equal(["Thesis"]))
                expect(collections.first(where: { $0.id.key == "PAPERS22" })?.parentNames).to(beEmpty())
                expect(collections.filter(\.hasUniqueName).map(\.id.key)).to(equal(["THESIS22"]))
            }

            it("lists collections whose parents form a cycle") {
                try! realm.write {
                    createCollection(key: "CYCLE222", name: "A", parentKey: "CYCLE333", items: [])
                    createCollection(key: "CYCLE333", name: "B", parentKey: "CYCLE222", items: [])
                }
                let collections = read { try ZoteroCollectionQuery.collections(in: $0) }
                expect(collections.first(where: { $0.id.key == "CYCLE222" })?.parentNames).to(equal(["B"]))
            }

            it("lists and resolves tags") {
                try! realm.write {
                    realm.add(RTag.create(name: "zcolored", color: "#ff0000", libraryId: .custom(.myLibrary), order: 0))
                    let emojiItem = createItem(key: "JJJJJJJJ", title: "Emoji", added: 0)
                    addTag("z 😀", to: emojiItem)
                    realm.add(RTag.create(name: "Group tag", color: "#ff0000", libraryId: .group(1), order: 0))
                }
                expect(read { try ZoteroTagQuery.tags(in: $0) }.map(\.name)).to(equal(["zcolored", "z 😀", "nested", "To-Read"]))
                expect(read { try ZoteroTagQuery.tags(matching: "READ", in: $0) }.map(\.name)).to(equal(["To-Read"]))
                let identifiers = ["To-Read", "missing", "Group tag"].map({ LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: $0) })
                expect(read { try ZoteroTagQuery.tags(for: identifiers, in: $0) }.map(\.name)).to(equal(["To-Read"]))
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
