//
//  UpdatableObjectSpec.swift
//  ZoteroTests
//
//  Created by Michal Rentka on 29.06.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

@testable import Zotero

import RealmSwift
import Nimble
import Quick

final class UpdatableObjectSpec: QuickSpec {
    override class func spec() {
        describe("an item object") {
            var realm: Realm!

            beforeSuite {
                let config = Realm.Configuration(inMemoryIdentifier: "TestsRealmConfig")
                realm = try! Realm(configuration: config)
            }

            beforeEach {
                try! realm.write {
                    realm.deleteAll()
                }
            }

            context("with json position fields") {
                it("creates upload parameters properly") {
                    let key = "AAAAAAAA"

                    try! realm.write {
                        let item = RItem()
                        item.key = key
                        item.rawType = ItemTypes.annotation
                        item.dateAdded = Date()
                        item.dateModified = item.dateAdded
                        item.annotationSortIndex = "12312|1234|12312"
                        realm.add(item)

                        let changes: RItemChanges = [.type, .fields]
                        item.changes.append(RObjectChange.create(changes: changes))

                        let typeField = RItemField()
                        typeField.key = FieldKeys.Item.Annotation.type
                        typeField.value = "highlight"
                        item.fields.append(typeField)

                        let sortField = RItemField()
                        sortField.key = FieldKeys.Item.Annotation.sortIndex
                        sortField.value = item.annotationSortIndex
                        sortField.changed = true
                        item.fields.append(sortField)

                        let textField = RItemField()
                        textField.key = FieldKeys.Item.Annotation.text
                        textField.value = "Some text"
                        textField.changed = true
                        item.fields.append(textField)

                        let positionTypeField = RItemField()
                        positionTypeField.key = "type"
                        positionTypeField.value = "CssSelector"
                        positionTypeField.baseKey = FieldKeys.Item.Annotation.position
                        positionTypeField.changed = true
                        item.fields.append(positionTypeField)

                        let positionValueField = RItemField()
                        positionValueField.key = "value"
                        positionValueField.value = "#content > div > div:first-child > div:nth-child(3)"
                        positionValueField.baseKey = FieldKeys.Item.Annotation.position
                        item.fields.append(positionValueField)

                        let positionRefinedByField = RItemField()
                        positionRefinedByField.key = "refinedBy"
                        positionRefinedByField.value = "{\"type\": \"TextPositionSelector\",\"start\": 1536, \"end\": 1705}"
                        positionRefinedByField.baseKey = FieldKeys.Item.Annotation.position
                        item.fields.append(positionRefinedByField)
                    }

                    let item = realm.objects(RItem.self).first!

                    guard let parameters = item.updateParameters else {
                        fail("Parameters are nil")
                        return
                    }

                    expect(parameters["key"] as? String).to(equal(key))
                    expect(parameters["itemType"] as? String).to(equal(ItemTypes.annotation))
                    expect(parameters[FieldKeys.Item.Annotation.sortIndex] as? String).to(equal(item.annotationSortIndex))
                    expect(parameters[FieldKeys.Item.Annotation.text] as? String).to(equal("Some text"))

                    guard let rawPosition = parameters["annotationPosition"] as? String,
                          let position = try? JSONSerialization.jsonObject(with: rawPosition.data(using: .utf8)!) as? [String: Any] else {
                        fail("position missing")
                        return
                    }

                    expect(position["type"] as? String).to(equal("CssSelector"))
                    expect(position["value"] as? String).to(equal("#content > div > div:first-child > div:nth-child(3)"))

                    guard let refinedBy = position["refinedBy"] as? [String: Any] else {
                        fail("refinedBy missing")
                        return
                    }

                    expect(refinedBy["type"] as? String).to(equal("TextPositionSelector"))
                    expect(refinedBy["start"] as? Int).to(equal(1536))
                    expect(refinedBy["end"] as? Int).to(equal(1705))
                }
            }

            context("with changes made during submission") {
                let key = "AAAAAAAA"
                let extraPredicate: NSPredicate = .key(FieldKeys.Item.extra)

                func loadItemResponse() throws -> ItemResponse {
                    let url = Bundle(for: Self.self).url(forResource: "test_thesis_item", withExtension: "json")!
                    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
                    return try ItemResponse(response: json, schemaController: TestControllers.schemaController)
                }

                func edit(extra: String) throws {
                    try EditItemFieldsDbRequest(
                        key: key,
                        libraryId: .custom(.myLibrary),
                        fieldValues: [KeyBaseKeyPair(key: FieldKeys.Item.extra, baseKey: nil): extra],
                        dateParser: TestControllers.dateParser
                    ).process(in: realm)
                }

                func markAsSynced(response: ItemResponse, changeUuids: [String]) throws {
                    try MarkItemAsSyncedAndUpdateDbRequest(
                        libraryId: .custom(.myLibrary),
                        response: response,
                        changeUuids: changeUuids,
                        schemaController: TestControllers.schemaController,
                        dateParser: TestControllers.dateParser
                    ).process(in: realm)
                }

                beforeEach {
                    try! realm.write {
                        _ = try StoreItemDbRequest(
                            response: loadItemResponse(),
                            schemaController: TestControllers.schemaController,
                            dateParser: TestControllers.dateParser,
                            preferRemoteData: true,
                            denyIncorrectCreator: false
                        ).process(in: realm)
                    }
                }

                it("submits a field which was edited again") {
                    let response = try! loadItemResponse()
                    let item = realm.objects(RItem.self).filter(.key(key)).first!

                    try! realm.write { try edit(extra: "Some") }
                    let submittedUuids = Array(item.changes.map({ $0.identifier }))
                    try! realm.write { try edit(extra: "Some text") }
                    try! realm.write { try markAsSynced(response: response, changeUuids: submittedUuids) }

                    expect(item.fields.filter(extraPredicate).first?.value).to(equal("Some text"))
                    expect(item.updateParameters?[FieldKeys.Item.extra] as? String).to(equal("Some text"))

                    try! realm.write { try markAsSynced(response: response, changeUuids: Array(item.changes.map({ $0.identifier }))) }

                    expect(item.isChanged).to(beFalse())
                    expect(item.fields.filter("changed = true")).to(beEmpty())
                }

                it("doesn't submit fields again when only other data changed") {
                    let response = try! loadItemResponse()
                    let item = realm.objects(RItem.self).filter(.key(key)).first!

                    try! realm.write { try edit(extra: "Some text") }
                    let submittedUuids = Array(item.changes.map({ $0.identifier }))
                    try! realm.write {
                        item.changes.append(RObjectChange.create(changes: RItemChanges.tags))
                        try markAsSynced(response: response, changeUuids: submittedUuids)
                    }

                    expect(item.changedFields).to(equal(.tags))
                    expect(item.fields.filter("changed = true")).to(beEmpty())
                    expect(item.updateParameters?[FieldKeys.Item.extra]).to(beNil())
                }

                it("reloads item detail only for remote changes") {
                    let item = realm.objects(RItem.self).filter(.key(key)).first!
                    var reloads: [Bool] = []
                    let token = item.observe(keyPaths: RItem.observableKeypathsForItemDetail) { change in
                        guard case .change(_, let changes) = change else { return }
                        reloads.append(ItemDetailActionHandler.shouldReloadData(for: changes))
                    }
                    defer { token.invalidate() }

                    // Old values are reported only for changes made on a different thread.
                    func writeInBackground(_ action: @escaping (Realm, RItem) throws -> Void) {
                        let configuration = realm.configuration
                        let group = DispatchGroup()
                        DispatchQueue.global().async(group: group) {
                            autoreleasepool {
                                let realm = try! Realm(configuration: configuration)
                                try! realm.write { try action(realm, realm.objects(RItem.self).filter(.key(key)).first!) }
                            }
                        }
                        group.wait()
                    }

                    func submissionResponse(version: Int) {
                        writeInBackground { realm, _ in
                            try MarkObjectsAsSyncedDbRequest<RItem>(libraryId: .custom(.myLibrary), keys: [key], changeUuids: [:], version: version).process(in: realm)
                        }
                    }

                    submissionResponse(version: 200)
                    expect(reloads).toEventually(equal([false]))
                    submissionResponse(version: 201)
                    expect(reloads).toEventually(equal([false, false]))

                    writeInBackground { _, item in
                        item.version = 202
                        item.changeType = .sync
                    }
                    expect(reloads).toEventually(equal([false, false, true]))
                }
            }

            context("when applying My Library last-read deletions") {
                it("throws and leaves the item's last-read value unchanged") {
                    let key = "AAAAAAAA"
                    let date = Date(timeIntervalSince1970: 1234)

                    try! realm.write {
                        let item = RItem()
                        item.key = key
                        item.rawType = ItemTypes.attachment
                        item.customLibraryKey = .myLibrary
                        item.dateAdded = Date()
                        item.dateModified = item.dateAdded
                        item.lastRead = date
                        item.updateEffectiveLastRead()
                        realm.add(item)
                    }

                    expect {
                        try realm.write {
                            try PerformLastReadDeletionsDbRequest(libraryId: .custom(.myLibrary), keys: [key]).process(in: realm)
                        }
                    }.to(throwError())

                    let item = realm.objects(RItem.self).first!
                    expect(item.lastRead).to(equal(date))
                    expect(item.effectiveLastRead).to(equal(date))
                }
            }
        }
    }
}
