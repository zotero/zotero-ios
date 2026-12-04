//
//  PDFAnnotationsSource.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 30/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift
import OrderedCollections
import RealmSwift

/// Lists annotations stored in the database together with annotations stored in the PDF file.
struct PDFAnnotationsSource: ReaderAnnotationsSource {
    /// Annotations stored in the PDF file.
    let documentAnnotations: Results<RDocumentAnnotation>?
    let documentAnnotationKeys: [PDFReaderAnnotationKey]
    let documentAnnotationUniqueBaseColors: [String]
    let displayName: String
    let username: String

    var extraFilterColors: [String] {
        // Annotations stored in the PDF file have no tags, so only their colors are offered.
        return documentAnnotationUniqueBaseColors
    }

    func annotation(for key: PDFReaderAnnotationKey, databaseAnnotations: Results<RItem>?) -> PDFAnnotation? {
        switch key.type {
        case .database:
            return databaseAnnotations?.filter(.key(key.key)).first.flatMap({ PDFDatabaseAnnotation(item: $0) })

        case .document:
            return documentAnnotations?.filter(.key(key.key)).first.flatMap({ PDFDocumentAnnotation(annotation: $0, displayName: displayName, username: username) })
        }
    }

    func readerAnnotation(for key: PDFReaderAnnotationKey, databaseAnnotations: Results<RItem>?) -> ReaderAnnotation? {
        return annotation(for: key, databaseAnnotations: databaseAnnotations)
    }

    func sortedKeys(databaseAnnotations: Results<RItem>?) -> (keys: OrderedSet<PDFReaderAnnotationKey>, isFilterAvailable: Bool) {
        var keys: OrderedSet<PDFReaderAnnotationKey> = []
        var filterAvailability = AnnotationsFilterAvailability(colors: documentAnnotationUniqueBaseColors)
        if let databaseAnnotations {
            for item in databaseAnnotations {
                guard let annotation = PDFDatabaseAnnotation(item: item), isValid(databaseAnnotation: annotation) else { continue }
                keys.append(PDFReaderAnnotationKey(key: item.key, sortIndex: item.annotationSortIndex, type: .database))
                filterAvailability.add(annotation)
            }
        }
        keys.append(contentsOf: documentAnnotationKeys)
        keys.sort(by: { lhs, rhs in
            if lhs.sortIndex != rhs.sortIndex {
                return lhs.sortIndex < rhs.sortIndex
            }
            if lhs.key != rhs.key {
                return lhs.key < rhs.key
            }
            return lhs.type == .database && rhs.type == .document
        })
        return (keys, filterAvailability.isAvailable(annotationCount: keys.count))

        func isValid(databaseAnnotation: PDFDatabaseAnnotation) -> Bool {
            guard databaseAnnotation._page != nil else { return false }

            switch databaseAnnotation.type {
            case .ink:
                if databaseAnnotation.item.paths.isEmpty {
                    DDLogError("PDFAnnotationsSource: \(databaseAnnotation.type) annotation \(databaseAnnotation.key) missing paths")
                    return false
                }

            case .highlight, .image, .note, .underline:
                if databaseAnnotation.item.rects.isEmpty {
                    DDLogError("PDFAnnotationsSource: \(databaseAnnotation.type) annotation \(databaseAnnotation.key) missing rects")
                    return false
                }

            case .freeText:
                if databaseAnnotation.item.rects.isEmpty {
                    DDLogError("PDFAnnotationsSource: \(databaseAnnotation.type) annotation \(databaseAnnotation.key) missing rects")
                    return false
                }
                if databaseAnnotation.fontSize == nil {
                    // Since free text annotations are created in AnnotationConverter using `setBoundingBox(annotation.boundingBox(boundingBoxConverter: boundingBoxConverter), transformSize: true)`
                    // it's ok even if they are missing `fontSize`, so we just log it and continue validation.
                    DDLogError("PDFAnnotationsSource: \(databaseAnnotation.type) annotation \(databaseAnnotation.key) missing fontSize")
                }
                if databaseAnnotation.rotation == nil {
                    DDLogError("PDFAnnotationsSource: \(databaseAnnotation.type) annotation \(databaseAnnotation.key) missing rotation")
                    return false
                }
            }

            // Sort index consists of 3 parts separated by "|":
            // - 1. page index (5 characters)
            // - 2. character offset (6 characters)
            // - 3. y position from top (5 characters)
            let sortIndex = databaseAnnotation.sortIndex
            let parts = sortIndex.split(separator: "|")
            if parts.count != 3 || parts[0].count != 5 || parts[1].count != 6 || parts[2].count != 5 {
                DDLogError("PDFAnnotationsSource: invalid sort index (\(sortIndex)) for \(databaseAnnotation.key)")
                return false
            }

            return true
        }
    }

    func canMerge(keys: Set<PDFReaderAnnotationKey>, databaseAnnotations: Results<RItem>?) -> Bool {
        guard keys.count > 1 else { return false }
        var page: Int?
        var type: AnnotationType?
        var color: String?
//        var rects: [CGRect]?

        let hasSameProperties: (PDFAnnotation) -> Bool = { annotation in
            // Check whether annotations of one type are selected
            if let type = type {
                if type != annotation.type {
                    return false
                }
            } else {
                type = annotation.type
            }
            // Check whether annotations of one color are selected
            if let color = color {
                if color != annotation.color {
                    return false
                }
            } else {
                color = annotation.color
            }
            return true
        }

        for key in keys {
            guard let annotation = annotation(for: key, databaseAnnotations: databaseAnnotations) else { return false }
            guard annotation.isSyncable else { return false }

            if let page = page {
                // Only 1 page can be selected
                if page != annotation.page {
                    return false
                }
            } else {
                page = annotation.page
            }

            switch annotation.type {
            case .ink:
                if !hasSameProperties(annotation) {
                    return false
                }

            case .highlight:
                return false
//                if !hasSameProperties(annotation) {
//                    return false
//                }
//                // Check whether rects are overlapping
//                if let rects = rects {
//                    if !rects(rects: rects, hasIntersectionWith: annotation.rects) {
//                        return false
//                    }
//                } else {
//                    rects = annotation.rects
//                }

            case .note, .image, .underline, .freeText:
                return false
            }
        }

        return true
    }

//    private func rects(rects lRects: [CGRect], hasIntersectionWith rRects: [CGRect]) -> Bool {
//        for rect in lRects {
//            if rRects.contains(where: { $0.intersects(rect) }) {
//                return true
//            }
//        }
//        return false
//    }
}
