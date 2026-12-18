//
//  CreateOrEditPDFAnnotationsDbRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 31.08.2022.
//  Copyright © 2022 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift
import RealmSwift

class CreateOrEditPDFAnnotationsDbRequest: CreateOrEditReaderAnnotationsDbRequest<PDFDocumentAnnotation> {
    /// Tags of deleted annotations, which are added to them if undo creates them again after their deletion was synced.
    let restoredTagsByKey: [String: [Tag]]
    let boundingBoxConverter: AnnotationBoundingBoxConverter

    init(
        attachmentKey: String,
        libraryId: LibraryIdentifier,
        annotations: [PDFDocumentAnnotation],
        restoredTagsByKey: [String: [Tag]] = [:],
        userId: Int,
        schemaController: SchemaController,
        boundingBoxConverter: AnnotationBoundingBoxConverter
    ) {
        self.restoredTagsByKey = restoredTagsByKey
        self.boundingBoxConverter = boundingBoxConverter
        super.init(attachmentKey: attachmentKey, libraryId: libraryId, annotations: annotations, userId: userId, schemaController: schemaController)
    }

    override func addTags(for annotation: PDFDocumentAnnotation, to item: RItem, isNew: Bool, database: Realm) {
        // Document annotations don't have tags, tags of PDF annotations are only changed by `EditTagsForItemDbRequest`.
        guard isNew, let tags = restoredTagsByKey[annotation.key], !tags.isEmpty else { return }

        let allTags = database.objects(RTag.self)
        for tag in tags {
            let rTag: RTag
            if let existing = allTags.filter(.name(tag.name, in: libraryId)).first {
                rTag = existing
            } else {
                rTag = .create(name: tag.name, color: tag.color, libraryId: libraryId)
                database.add(rTag)
            }

            let rTypedTag = RTypedTag()
            rTypedTag.type = tag.type
            database.add(rTypedTag)
            rTypedTag.item = item
            rTypedTag.tag = rTag
        }
    }

    override func addFields(for annotation: PDFDocumentAnnotation, to item: RItem, database: Realm) {
        super.addFields(for: annotation, to: item, database: database)

        for field in FieldKeys.Item.Annotation.extraPDFFields(for: annotation.type) {
            let rField = RItemField()
            rField.key = field.key
            rField.baseKey = field.baseKey
            rField.changed = true

            switch field.key {
            case FieldKeys.Item.Annotation.Position.pageIndex where field.baseKey == FieldKeys.Item.Annotation.position:
                rField.value = "\(annotation.page)"

            case FieldKeys.Item.Annotation.Position.lineWidth where field.baseKey == FieldKeys.Item.Annotation.position:
                rField.value = annotation.lineWidth.flatMap({ "\(Decimal($0).rounded(to: 3))" }) ?? ""

            case FieldKeys.Item.Annotation.pageLabel:
                rField.value = annotation.pageLabel

            case FieldKeys.Item.Annotation.Position.rotation where field.baseKey == FieldKeys.Item.Annotation.position:
                rField.value = "\(annotation.rotation ?? 0)"

            case FieldKeys.Item.Annotation.Position.fontSize where field.baseKey == FieldKeys.Item.Annotation.position:
                rField.value = "\(annotation.fontSize ?? 0)"

            default:
                DDLogWarn("CreatePDFAnnotationsDbRequest: unknown field, assigning empty value - \(field.key)")
                rField.value = ""
            }

            item.fields.append(rField)
        }
    }

    override func addAdditionalProperties(for annotation: PDFDocumentAnnotation, to item: RItem, changes: inout RItemChanges, database: Realm) {
        add(rects: annotation.rects, to: item, changes: &changes, database: database)
        if let nextPageRects = annotation.nextPageRects {
            add(nextPageRects: nextPageRects, to: item, changes: &changes, database: database)
        }
        add(paths: annotation.paths, to: item, changes: &changes, database: database)
    }

    /// Stores rects of the next page part of an annotation spanning a page break. If they are not available (`PDFDocumentAnnotation.nextPageRects` is `nil`),
    /// stored `nextPageRects` are kept, so that editing such annotation in a way which doesn't know about the next page part doesn't drop it.
    private func add(nextPageRects: [CGRect], to item: RItem, changes: inout RItemChanges, database: Realm) {
        if !item.nextPageRects.isEmpty {
            item.nextPageRects.removeAll()
            changes.insert(.rects)
        }
        guard !nextPageRects.isEmpty, let annotation = PDFDatabaseAnnotation(item: item) else { return }

        let page = UInt(annotation.page + 1)

        for rect in nextPageRects {
            let dbRect = boundingBoxConverter.convertToDb(rect: rect, page: page) ?? rect

            let rRect = RRect()
            rRect.minX = Double(dbRect.minX)
            rRect.minY = Double(dbRect.minY)
            rRect.maxX = Double(dbRect.maxX)
            rRect.maxY = Double(dbRect.maxY)
            item.nextPageRects.append(rRect)
        }
        changes.insert(.rects)
    }

    private func add(rects: [CGRect], to item: RItem, changes: inout RItemChanges, database: Realm) {
        if !item.rects.isEmpty {
            item.rects.removeAll()
            changes.insert(.rects)
        }
        guard !rects.isEmpty, let annotation = PDFDatabaseAnnotation(item: item) else { return }

        let page = UInt(annotation.page)

        for rect in rects {
            let dbRect = boundingBoxConverter.convertToDb(rect: rect, page: page) ?? rect
            
            let rRect = RRect()
            rRect.minX = Double(dbRect.minX)
            rRect.minY = Double(dbRect.minY)
            rRect.maxX = Double(dbRect.maxX)
            rRect.maxY = Double(dbRect.maxY)
            item.rects.append(rRect)
        }
        changes.insert(.rects)
    }

    private func add(paths: [[CGPoint]], to item: RItem, changes: inout RItemChanges, database: Realm) {
        if !item.paths.isEmpty {
            item.paths.removeAll()
            changes.insert(.paths)
        }
        guard !paths.isEmpty, let annotation = PDFDatabaseAnnotation(item: item) else { return }

        let page = UInt(annotation.page)

        for (idx, path) in paths.enumerated() {
            let rPath = RPath()
            rPath.sortIndex = idx

            for (idy, point) in path.enumerated() {
                let dbPoint = boundingBoxConverter.convertToDb(point: point, page: page) ?? point

                let rXCoordinate = RPathCoordinate()
                rXCoordinate.value = Double(dbPoint.x)
                rXCoordinate.sortIndex = idy * 2
                rPath.coordinates.append(rXCoordinate)

                let rYCoordinate = RPathCoordinate()
                rYCoordinate.value = Double(dbPoint.y)
                rYCoordinate.sortIndex = (idy * 2) + 1
                rPath.coordinates.append(rYCoordinate)
            }

            item.paths.append(rPath)
        }

        changes.insert(.paths)
    }
}
