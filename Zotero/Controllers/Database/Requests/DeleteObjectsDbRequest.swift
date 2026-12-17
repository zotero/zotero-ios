//
//  DeleteObjectsDbRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 08/05/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

struct DeleteObjectsDbRequest<Obj: DeletableObject>: DbRequest {
    let keys: [String]
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        let objects = database.objects(Obj.self).filter(.keys(self.keys, in: self.libraryId))
        database.delete(deletable: objects)
    }
}

/// Deletes objects whose deletion was submitted to the backend. Objects which were restored locally in the meantime (e.g. by undo) are kept and marked as changed,
/// so that they are created again by the next sync.
struct DeleteSubmittedObjectsDbRequest<Obj: DeletableObject & Updatable & Syncable>: DbRequest {
    let keys: [String]
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        let objects = database.objects(Obj.self).filter(.keys(keys, in: libraryId))
        // Restoring an object marks its children as changed too, so objects to delete are collected first.
        let deletedKeys = Array(objects.filter(.deleted(true)).map({ $0.key }))
        for object in objects where !object.isInvalidated && !object.deleted {
            object.markAsChanged(in: database)
        }
        database.delete(deletable: database.objects(Obj.self).filter(.keys(deletedKeys, in: libraryId)))
    }
}
