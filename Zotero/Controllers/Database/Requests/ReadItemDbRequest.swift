//
//  ReadItemDbRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 10/10/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

struct ReadItemDbRequest: DbResponseRequest {
    typealias Response = RItem

    let libraryId: LibraryIdentifier
    let key: String

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> RItem {
        guard let item = database.objects(RItem.self).uniqueObject(key: key, libraryId: libraryId) else {
            throw DbError.objectNotFound
        }
        return item
    }
}

struct ReadItemsWithKeysDbRequest: DbResponseRequest {
    typealias Response = Results<RItem>

    let keys: Set<String>
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> Results<RItem> {
        return database.objects(RItem.self).filter(.keys(keys, in: libraryId))
    }
}
