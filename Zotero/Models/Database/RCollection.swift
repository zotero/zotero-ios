//
//  RCollection.swift
//  Zotero
//
//  Created by Michal Rentka on 07/02/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

struct RCollectionChanges: OptionSet {
    typealias RawValue = Int16

    let rawValue: Int16

    init(rawValue: Int16) {
        self.rawValue = rawValue
    }
}

extension RCollectionChanges {
    static let name = RCollectionChanges(rawValue: 1 << 0)
    static let parent = RCollectionChanges(rawValue: 1 << 1)
    static let trash = RCollectionChanges(rawValue: 1 << 2)
    static let all: RCollectionChanges = [.name, .parent, .trash]
}

final class RCollection: Object {
    static let observableKeypathsForList: [String] = ["name", "parentKey", "items", "trash", "showsInCarPlay"]
    // `key` never changes, so only insertions and deletions are reported.
    static let observableKeypathsForCount: [String] = ["key"]

    @Persisted(indexed: true) var key: String
    @Persisted var name: String
    @Persisted var sortName: String
    @Persisted var dateModified: Date
    @Persisted var parentKey: String?
    @Persisted var collapsed: Bool = true
    /// Local only. Whether the collection is listed in CarPlay.
    @Persisted var showsInCarPlay: Bool = false
    @Persisted var lastUsed: Date
    @Persisted var items: List<RItem>
    @Persisted var customLibraryKey: RCustomLibraryType?
    @Persisted var groupKey: Int?
    /// Indicates which local changes need to be synced to backend
    @Persisted var changes: List<RObjectChange>
    /// Date indicating when this collection was moved to trash
    @Persisted var trashDate: Date?

    // MARK: - Sync data
    /// Indicates local version of object
    @Persisted(indexed: true) var version: Int
    /// State which indicates whether object is synced with backend data, see ObjectSyncState for more info
    @Persisted var syncState: ObjectSyncState
    /// Date when last sync attempt was performed on this object
    @Persisted var lastSyncDate: Date
    /// Number of retries for sync of this object
    @Persisted var syncRetries: Int
    /// Raw value for `UpdatableChangeType`, indicates whether current update of item has been made by user or sync process.
    @Persisted var changeType: UpdatableChangeType
    /// Indicates whether the object is deleted locally and needs to be synced with backend
    @Persisted var deleted: Bool
    /// Indicates whether the object is trashed locally and needs to be synced with backend
    @Persisted var trash: Bool

    static func sortName(from name: String) -> String {
        return name.folding(options: .diacriticInsensitive, locale: .current).trimmingCharacters(in: CharacterSet(charactersIn: "[]'\"")).lowercased()
    }

    func updateSortName() {
        let newName = RCollection.sortName(from: name)
        if newName != sortName {
            sortName = newName
        }
    }

    // MARK: - Sync properties

    var changedFields: RCollectionChanges {
        var changes: RCollectionChanges = []
        for change in self.changes {
            changes.insert(RCollectionChanges(rawValue: change.rawChanges))
        }
        return changes
    }
}
