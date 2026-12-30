//
//  LibraryObjectIdentifier.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import AppIntents
import Foundation

/// Identifies an object across libraries. The string form is stored by the system (Shortcuts, Spotlight, Siri) and shared between devices, so its
/// format can't change.
struct LibraryObjectIdentifier: Hashable, Sendable {
    let libraryId: LibraryIdentifier
    let key: String
}

extension LibraryObjectIdentifier: LosslessStringConvertible {
    private static let separator: Character = ":"
    private static let myLibraryPrefix = "myLibrary"
    private static let groupPrefix = "g"

    var description: String {
        switch libraryId {
        case .custom(.myLibrary):
            return "\(Self.myLibraryPrefix)\(Self.separator)\(key)"

        case .group(let groupId):
            return "\(Self.groupPrefix)\(Self.separator)\(groupId)\(Self.separator)\(key)"
        }
    }

    init?(_ description: String) {
        // Key is the rest of the string, since names of tags can contain the separator.
        let isGroup = description.hasPrefix("\(Self.groupPrefix)\(Self.separator)")
        let parts = description.split(separator: Self.separator, maxSplits: isGroup ? 2 : 1, omittingEmptySubsequences: false).map(String.init)
        guard let key = parts.last, !key.isEmpty else { return nil }

        switch (parts.first, parts.count) {
        case (Self.myLibraryPrefix, 2):
            libraryId = .custom(.myLibrary)

        case (Self.groupPrefix, 3):
            guard let groupId = Int(parts[1]), groupId > 0 else { return nil }
            libraryId = .group(groupId)

        default:
            return nil
        }
        self.key = key
    }
}

extension LibraryObjectIdentifier: EntityIdentifierConvertible {
    var entityIdentifierString: String {
        return description
    }

    static func entityIdentifier(for entityIdentifierString: String) -> LibraryObjectIdentifier? {
        return LibraryObjectIdentifier(entityIdentifierString)
    }
}
