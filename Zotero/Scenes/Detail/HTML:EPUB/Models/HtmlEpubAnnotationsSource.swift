//
//  HtmlEpubAnnotationsSource.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 30/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import OrderedCollections
import RealmSwift

/// Lists annotations stored in the database, which the reader can show.
struct HtmlEpubAnnotationsSource: ReaderAnnotationsSource {
    let kind: HtmlEpubReaderState.Kind

    func annotation(for key: String, databaseAnnotations: Results<RItem>?) -> HtmlEpubDatabaseAnnotation? {
        return databaseAnnotations?.filter(.key(key)).first.flatMap({ HtmlEpubDatabaseAnnotation(item: $0) })
    }

    func sortedKeys(databaseAnnotations: Results<RItem>?) -> (keys: OrderedSet<String>, isFilterAvailable: Bool) {
        var keys: OrderedSet<String> = []
        var filterAvailability = AnnotationsFilterAvailability()
        if let databaseAnnotations {
            for item in databaseAnnotations {
                guard let annotation = HtmlEpubDatabaseAnnotation(item: item), isValid(annotation: annotation) else { continue }
                keys.append(item.key)
                filterAvailability.add(annotation)
            }
        }
        return (keys, filterAvailability.isAvailable(annotationCount: keys.count))

        /// Annotations which the reader can't anchor, or can't show, are not listed.
        func isValid(annotation: HtmlEpubDatabaseAnnotation) -> Bool {
            guard kind.supports(annotationType: annotation.type), !annotation.sortIndex.isEmpty else { return false }
            return !annotation.item.rects.isEmpty || annotation.item.fields.contains(where: { $0.baseKey == FieldKeys.Item.Annotation.position })
        }
    }
}
