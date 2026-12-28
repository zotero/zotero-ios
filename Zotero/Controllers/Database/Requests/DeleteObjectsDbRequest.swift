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

/// Deletes annotations whose deletion was submitted to the backend, other items are ignored. Annotations restored locally in the meantime (by undo) are kept
/// and marked as changed, so that they are created again by the next sync.
struct DeleteSubmittedAnnotationsDbRequest: DbRequest {
    let keys: [String]
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        let annotations = database.objects(RItem.self).filter(.keys(keys, in: libraryId)).filter(.item(type: ItemTypes.annotation))
        for annotation in annotations.filter(.deleted(false)) {
            annotation.markAsChanged(in: database)
        }
        database.delete(deletable: annotations.filter(.deleted(true)))
    }
}
