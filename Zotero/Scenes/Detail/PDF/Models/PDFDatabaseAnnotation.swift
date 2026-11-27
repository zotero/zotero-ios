//
//  PDFDatabaseAnnotation.swift
//  Zotero
//
//  Created by Michal Rentka on 26.08.2022.
//  Copyright © 2022 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import PSPDFKit

struct PDFDatabaseAnnotation {
    let item: RItem
    let type: AnnotationType

    init?(item: RItem) {
        guard let type = AnnotationType(rawValue: item.annotationType) else {
            DDLogWarn("PDFDatabaseAnnotation: \(item.key) unknown annotation type \(item.annotationType)")
            return nil
        }
        guard AnnotationsConfig.supported.contains(type.kind) else {
            DDLogWarn("PDFDatabaseAnnotation: \(item.key) unsupported annotation type \(type)")
            return nil
        }
        self.item = item
        self.type = type
    }

    var _page: Int? {
        guard let rawValue = item.fieldValue(for: FieldKeys.Item.Annotation.Position.pageIndex) else { return nil }
        guard let page = Int(rawValue) else {
            DDLogError("PDFDatabaseAnnotation: \(key) page incorrect format \(rawValue)")
            // Page is not an int, try double or fail
            return Double(rawValue).flatMap(Int.init)
        }
        return page
    }

    var lineWidth: CGFloat? {
        return (item.fields.filter(.key(FieldKeys.Item.Annotation.Position.lineWidth)).first?.value).flatMap(Double.init).flatMap(CGFloat.init)
    }

    func author(displayName: String, username: String) -> String {
        if let authorName = item.fields.filter(.key(FieldKeys.Item.Annotation.authorName)).first?.value {
            return authorName
        }

        if let createdBy = item.createdBy {
            if !createdBy.name.isEmpty {
                return createdBy.name
            }

            if !createdBy.username.isEmpty {
                return createdBy.username
            }
        }

        if !displayName.isEmpty {
            return displayName
        }

        if !username.isEmpty {
            return username
        }

        return L10n.unknown
    }

    var fontSize: CGFloat? {
        return (item.fields.filter(.key(FieldKeys.Item.Annotation.Position.fontSize)).first?.value).flatMap(Double.init).flatMap(CGFloat.init)
    }

    var rotation: UInt? {
        guard let rotation = (item.fields.filter(.key(FieldKeys.Item.Annotation.Position.rotation)).first?.value).flatMap(Double.init) else { return nil }
        return UInt(round(rotation))
    }

    var createdByUserId: Int? {
        return item.createdBy?.identifier
    }

    func editability(currentUserId: Int, library: Library) -> AnnotationEditability {
        return editability(currentUserId: currentUserId, libraryId: library.identifier, metadataEditable: library.metadataEditable)
    }

    func editability(currentUserId: Int, libraryId: LibraryIdentifier, metadataEditable: Bool) -> AnnotationEditability {
        guard metadataEditable else { return .notEditable }
        switch libraryId {
        case .custom:
            return .editable

        case .group:
            return isAuthor(currentUserId: currentUserId) ? .editable : .notEditable
        }
    }

    func rects(boundingBoxConverter: AnnotationBoundingBoxConverter) -> [CGRect] {
        guard let page = _page else { return [] }
        return item.rects
            .map({ CGRect(x: $0.minX, y: $0.minY, width: ($0.maxX - $0.minX), height: ($0.maxY - $0.minY)) })
            .compactMap({ boundingBoxConverter.convertFromDb(rect: $0, page: PageIndex(page))?.rounded(to: 3) })
    }

    var hasNextPagePart: Bool {
        switch type {
        case .highlight, .underline:
            return !item.nextPageRects.isEmpty

        case .note, .image, .ink, .freeText:
            return false
        }
    }

    func nextPageRects(boundingBoxConverter: AnnotationBoundingBoxConverter) -> [CGRect] {
        guard hasNextPagePart, let page = _page else { return [] }
        return item.nextPageRects
            .map({ CGRect(x: $0.minX, y: $0.minY, width: ($0.maxX - $0.minX), height: ($0.maxY - $0.minY)) })
            .compactMap({ boundingBoxConverter.convertFromDb(rect: $0, page: PageIndex(page + 1))?.rounded(to: 3) })
    }

    func paths(boundingBoxConverter: AnnotationBoundingBoxConverter) -> [[CGPoint]] {
        guard let page = _page else { return [] }
        let pageIndex = PageIndex(page)
        var paths: [[CGPoint]] = []
        for path in item.paths.sorted(byKeyPath: "sortIndex") {
            guard path.coordinates.count % 2 == 0 else { continue }
            let sortedCoordinates = path.coordinates.sorted(byKeyPath: "sortIndex")
            let lines = (0..<(path.coordinates.count / 2)).compactMap({ idx -> CGPoint? in
                let point = CGPoint(x: sortedCoordinates[idx * 2].value, y: sortedCoordinates[(idx * 2) + 1].value)
                return boundingBoxConverter.convertFromDb(point: point, page: pageIndex)?.rounded(to: 3)
            })
            paths.append(lines)
        }
        return paths
    }
}

extension PDFDatabaseAnnotation: DatabaseReaderAnnotation {}

extension PDFDatabaseAnnotation: PDFAnnotation {
    var readerKey: PDFReaderAnnotationKey {
        return .init(key: key, type: .database)
    }

    var page: Int {
        return _page ?? 0
    }

    var color: String {
        return item.fieldValue(for: FieldKeys.Item.Annotation.color) ?? "#000000"
    }
}
