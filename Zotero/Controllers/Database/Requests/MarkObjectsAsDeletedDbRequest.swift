//
//  MarkObjectsAsDeletedDbRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 06/05/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

struct MarkObjectsAsDeletedDbRequest<Obj: DeletableObject&Updatable>: DbRequest {
    let keys: [String]
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        for object in database.objects(Obj.self).filter(.keys(self.keys, in: self.libraryId)) {
            guard !object.deleted else { continue }
            object.deleted = true
            object.changeType = .user
        }
    }
}

/// Marks annotations as deleted and returns their tags by key. Tags are deleted together with annotations when their deletion is synced, so they're kept
/// to be added back if the annotations are restored afterwards.
struct MarkAnnotationsAsDeletedDbRequest: DbResponseRequest {
    typealias Response = [String: [Tag]]

    let keys: [String]
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws -> [String: [Tag]] {
        var tagsByKey: [String: [Tag]] = [:]
        for item in database.objects(RItem.self).filter(.keys(keys, in: libraryId)) {
            guard !item.deleted else { continue }
            item.deleted = true
            item.changeType = .user
            if !item.tags.isEmpty {
                tagsByKey[item.key] = item.tags.map({ Tag(tag: $0) })
            }
        }
        return tagsByKey
    }
}

/// Marks only items and collections which are still in trash as deleted. Objects restored in the meantime (e.g. by sync while a deletion confirmation was shown) are skipped.
struct MarkTrashedObjectsAsDeletedDbRequest: DbRequest {
    let itemKeys: [String]
    let collectionKeys: [String]
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        if !itemKeys.isEmpty {
            markAsDeleted(database.objects(RItem.self).filter(trashedPredicate(for: itemKeys)))
        }
        if !collectionKeys.isEmpty {
            markAsDeleted(database.objects(RCollection.self).filter(trashedPredicate(for: collectionKeys)))
        }

        func trashedPredicate(for keys: [String]) -> NSPredicate {
            return NSCompoundPredicate(andPredicateWithSubpredicates: [.keys(keys, in: libraryId), .isTrash(true), .deleted(false)])
        }

        func markAsDeleted<Obj: DeletableObject&Updatable>(_ objects: Results<Obj>) {
            for object in objects {
                object.deleted = true
                object.changeType = .user
            }
        }
    }
}
