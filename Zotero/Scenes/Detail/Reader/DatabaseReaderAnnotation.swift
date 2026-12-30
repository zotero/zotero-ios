//
//  DatabaseReaderAnnotation.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 26/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift

/// Reader annotation stored in the database, read lazily from its `RItem`.
protocol DatabaseReaderAnnotation: ReaderAnnotation {
    var item: RItem { get }
}

extension DatabaseReaderAnnotation {
    var key: String {
        return item.key
    }

    var pageLabel: String {
        return item.fieldValue(for: FieldKeys.Item.Annotation.pageLabel) ?? ""
    }

    var comment: String {
        return item.fieldValue(for: FieldKeys.Item.Annotation.comment) ?? ""
    }

    var text: String? {
        return item.fields.filter(.key(FieldKeys.Item.Annotation.text)).first?.value
    }

    var sortIndex: String {
        return item.annotationSortIndex
    }

    var dateAdded: Date {
        return item.dateAdded
    }

    var dateModified: Date {
        return item.dateModified
    }

    var tags: [Tag] {
        return item.tags.map({ Tag(tag: $0) })
    }

    var isSyncable: Bool {
        return true
    }

    func isAuthor(currentUserId: Int) -> Bool {
        if item.libraryId == .custom(.myLibrary) {
            return true
        }
        guard let user = item.createdBy else {
            DDLogWarn("DatabaseReaderAnnotation: \(key) has no author")
            return false
        }
        return user.identifier == currentUserId
    }
}
