//
//  StoreStyleDbRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 04.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

/// Stores an installed style and its parent. Returns filenames of styles which are no longer used and can be removed.
struct StoreStyleDbRequest: DbResponseRequest {
    typealias Response = [String]

    let style: Style
    let dependency: Style?

    var needsWrite: Bool { return true }

    func process(in database: Realm) throws -> [String] {
        var unusedFilenames: [String] = []
        let (rStyle, existed) = self.style(for: self.style.identifier, database: database)
        if existed && !rStyle.filename.isEmpty && rStyle.filename != self.style.filename {
            // Re-imported custom style is stored in a new file.
            unusedFilenames.append(rStyle.filename)
        }
        rStyle.href = self.style.href.absoluteString
        rStyle.title = self.style.title
        rStyle.updated = self.style.updated
        rStyle.filename = self.style.filename
        rStyle.installed = true
        rStyle.isCustom = self.style.isCustom
        rStyle.supportsBibliography = self.style.supportsBibliography
        rStyle.isNoteStyle = self.style.isNoteStyle
        rStyle.defaultLocale = self.style.defaultLocale ?? ""

        let oldDependency = rStyle.dependency

        if let dependency = self.dependency {
            let (rDependency, existed) = self.style(for: dependency.identifier, database: database)
            rDependency.updated = dependency.updated
            rDependency.filename = dependency.filename
            rDependency.href = dependency.href.absoluteString
            rDependency.title = dependency.title
            rDependency.supportsBibliography = dependency.supportsBibliography
            rDependency.isNoteStyle = dependency.isNoteStyle
            rDependency.defaultLocale = dependency.defaultLocale ?? ""
            if !existed {
                rDependency.installed = false
                rDependency.isCustom = dependency.isCustom
            }

            rStyle.supportsBibliography = dependency.supportsBibliography
            rStyle.dependency = rDependency
        } else {
            rStyle.dependency = nil
        }

        // Re-imported style can have a different parent or no parent. Remove the previous parent if it's hidden and nothing else depends on it.
        if let oldDependency, oldDependency.identifier != rStyle.dependency?.identifier, !oldDependency.installed, oldDependency.dependent.isEmpty {
            unusedFilenames.append(oldDependency.filename)
            database.delete(oldDependency)
        }

        return unusedFilenames
    }

    private func style(for identifier: String, database: Realm) -> (RStyle, Bool) {
        if let existing = database.object(ofType: RStyle.self, forPrimaryKey: identifier) {
            return (existing, true)
        } else {
            let rStyle = RStyle()
            rStyle.identifier = identifier
            database.add(rStyle)
            return (rStyle, false)
        }
    }
}
