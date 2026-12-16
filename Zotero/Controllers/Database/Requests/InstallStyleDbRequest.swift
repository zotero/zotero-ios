//
//  InstallStyleDbRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 10.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

/// Installs a repository style which is already in the database. Returns `false` if the style needs to be downloaded.
struct InstallStyleDbRequest: DbResponseRequest {
    enum Error: Swift.Error {
        /// A custom style with the same identifier is installed, the repository style can't replace it.
        case customStyleExists(title: String)
    }

    typealias Response = Bool

    let identifier: String

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws -> Bool {
        guard let existing = database.object(ofType: RStyle.self, forPrimaryKey: self.identifier) else { return false }
        if existing.isCustom {
            throw Error.customStyleExists(title: existing.title)
        }
        existing.installed = true
        return true
    }
}
