//
//  CreateOrEditReaderAnnotationsDbRequest.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 20/9/24.
//  Copyright © 2024 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift
import RealmSwift

class CreateOrEditReaderAnnotationsDbRequest<Annotation: ReaderAnnotation>: DbRequest {
    let attachmentKey: String
    let libraryId: LibraryIdentifier
    let annotations: [Annotation]
    let userId: Int
    unowned let schemaController: SchemaController

    var needsWrite: Bool { return true }

    init(attachmentKey: String, libraryId: LibraryIdentifier, annotations: [Annotation], userId: Int, schemaController: SchemaController) {
        self.attachmentKey = attachmentKey
        self.libraryId = libraryId
        self.annotations = annotations
        self.userId = userId
        self.schemaController = schemaController
    }

    func process(in database: Realm) throws {
        guard let parent = database.objects(RItem.self).uniqueObject(key: attachmentKey, libraryId: libraryId) else { return }

        for annotation in annotations {
            create(annotation: annotation, parent: parent, in: database)
        }
    }

    func create(annotation: Annotation, parent: RItem, in database: Realm) {
        let item: RItem
        let isNew: Bool

        if let _item = database.objects(RItem.self).uniqueObject(key: annotation.key, libraryId: libraryId) {
            // If item exists and was already deleted locally and not yet synced, we re-add the item
            item = _item
            item.deleted = false
            isNew = false
        } else {
            // If item didn't exist, create it
            item = RItem()
            item.key = annotation.key
            item.rawType = ItemTypes.annotation
            item.localizedType = schemaController.localized(itemType: ItemTypes.annotation) ?? ""
            item.libraryId = libraryId
            item.dateAdded = annotation.dateAdded
            database.add(item)
            isNew = true
        }

        item.annotationType = annotation.type.rawValue
        item.syncState = .synced
        item.changeType = .user
        item.htmlFreeContent = annotation.comment.isEmpty ? nil : annotation.comment.strippedRichTextTags
        item.dateModified = annotation.dateModified
        item.parent = parent

        if annotation.isAuthor(currentUserId: userId) {
            let user = database.object(ofType: RUser.self, forPrimaryKey: userId)
            item.createdBy = user
            if user == nil {
                DDLogWarn("CreateReaderAnnotationsDbRequest: user not found for userId \(userId) when creating annotation \(annotation.key) in library \(libraryId)")
            }
        }

        addFields(for: annotation, to: item, database: database)
        addTags(for: annotation, to: item, isNew: isNew, database: database)
        // We need to submit tags on creation even if they are empty, so we need to mark them as changed
        var changes: RItemChanges = [.parent, .fields, .type, .tags]
        addAdditionalProperties(for: annotation, to: item, changes: &changes, database: database)
        item.changes.append(RObjectChange.create(changes: changes))
    }

    func addFields(for annotation: Annotation, to item: RItem, database: Realm) {
        if !item.fields.isEmpty {
            item.fields.removeAll()
        }

        for field in FieldKeys.Item.Annotation.mandatoryApiFields(for: annotation.type) {
            let rField = RItemField()
            rField.key = field.key
            rField.baseKey = field.baseKey
            rField.changed = true

            switch field.key {
            case FieldKeys.Item.Annotation.type:
                rField.value = annotation.type.rawValue

            case FieldKeys.Item.Annotation.color:
                rField.value = annotation.color

            case FieldKeys.Item.Annotation.comment:
                rField.value = annotation.comment

            case FieldKeys.Item.Annotation.sortIndex:
                rField.value = annotation.sortIndex
                item.annotationSortIndex = annotation.sortIndex

            case FieldKeys.Item.Annotation.text:
                rField.value = annotation.text ?? ""

            default:
                break
            }

            item.fields.append(rField)
        }
    }

    func addTags(for annotation: Annotation, to item: RItem, isNew: Bool, database: Realm) {
        if !item.tags.isEmpty {
            database.delete(item.tags)
        }
    }

    func addAdditionalProperties(for annotation: Annotation, to item: RItem, changes: inout RItemChanges, database: Realm) { }
}
