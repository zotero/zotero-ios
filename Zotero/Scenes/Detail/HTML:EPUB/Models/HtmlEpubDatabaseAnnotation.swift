//
//  HtmlEpubDatabaseAnnotation.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 26/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift

/// Annotation stored in the database, read lazily from its `RItem`. The item should be frozen, so that the annotation keeps its values when the database changes.
struct HtmlEpubDatabaseAnnotation {
    let item: RItem
    let type: AnnotationType

    init?(item: RItem) {
        guard let type = AnnotationType(rawValue: item.annotationType) else {
            DDLogWarn("HtmlEpubDatabaseAnnotation: \(item.key) unknown annotation type \(item.annotationType)")
            return nil
        }
        self.item = item
        self.type = type
    }

    var author: String {
        return item.createdBy?.username ?? ""
    }
}

extension HtmlEpubDatabaseAnnotation: DatabaseReaderAnnotation {
    var lineWidth: CGFloat? {
        return 0
    }

    var color: String {
        return item.fieldValue(for: FieldKeys.Item.Annotation.color) ?? ""
    }

    var fontSize: CGFloat? {
        return 12
    }

    func author(displayName: String, username: String) -> String {
        return author
    }

    func editability(currentUserId: Int, library: Library) -> AnnotationEditability {
        switch library.identifier {
        case .custom:
            return library.metadataEditable ? .editable : .notEditable

        case .group:
            if !library.metadataEditable {
                return .notEditable
            }
            return isAuthor(currentUserId: currentUserId) ? .editable : .deletable
        }
    }
}
