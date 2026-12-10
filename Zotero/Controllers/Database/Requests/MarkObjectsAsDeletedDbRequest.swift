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

/// Marks only objects which are still in trash as deleted. Objects restored in the meantime (e.g. by sync while a deletion confirmation was shown) are skipped.
struct MarkTrashedObjectsAsDeletedDbRequest<Obj: DeletableObject&Updatable&Trashable>: DbRequest {
    let keys: [String]
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [.keys(keys, in: libraryId), .isTrash(true), .deleted(false)])
        for object in database.objects(Obj.self).filter(predicate) {
            object.deleted = true
            object.changeType = .user
        }
    }
}
