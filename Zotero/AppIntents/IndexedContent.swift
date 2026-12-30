//
//  IndexedContent.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import Foundation

import RealmSwift

/// Reads the content of My Library which belongs to the Spotlight index.
enum IndexedContent {
    /// Standalone notes are indexed only as notes.
    @Sendable static func itemIdentifiers(in coordinator: DbCoordinator) throws -> [LibraryObjectIdentifier] {
        let request = ReadItemsDbRequest(collectionId: .custom(.all), libraryId: .custom(.myLibrary))
        return identifiers(of: try coordinator.perform(request: request).filter(.item(notTypeIn: [ItemTypes.note])))
    }

    @Sendable static func noteIdentifiers(in coordinator: DbCoordinator) throws -> [LibraryObjectIdentifier] {
        return identifiers(of: try coordinator.perform(request: ReadAvailableItemsDbRequest(type: ItemTypes.note, libraryId: .custom(.myLibrary))))
    }

    /// Annotations without any text, such as drawings, can't be searched for.
    @Sendable static func annotationIdentifiers(in coordinator: DbCoordinator) throws -> [LibraryObjectIdentifier] {
        let predicate = NSCompoundPredicate(orPredicateWithSubpredicates: [
            NSPredicate(format: "htmlFreeContent != nil and htmlFreeContent != \"\""),
            NSPredicate(format: "tags.@count > 0"),
            NSPredicate(format: "subquery(fields, $field, $field.key = %@ and $field.value != \"\").@count > 0", FieldKeys.Item.Annotation.text)
        ])
        let request = ReadAvailableItemsDbRequest(type: ItemTypes.annotation, libraryId: .custom(.myLibrary))
        return identifiers(of: try coordinator.perform(request: request).filter(predicate))
    }

    @Sendable static func items(for identifiers: [LibraryObjectIdentifier], in coordinator: DbCoordinator) throws -> [ZoteroItemEntity] {
        let collections = try ZoteroItemQuery.collections(in: coordinator)
        return Array(try ZoteroItemQuery.items(for: identifiers, transform: { ZoteroItemEntity(item: $0, collections: collections) }, in: coordinator).values)
    }

    @Sendable static func notes(for identifiers: [LibraryObjectIdentifier], in coordinator: DbCoordinator) throws -> [ZoteroNoteEntity] {
        return try ZoteroChildItems.entities(type: ItemTypes.note, for: identifiers, in: coordinator, transform: ZoteroNoteEntity.init)
    }

    @Sendable static func annotations(for identifiers: [LibraryObjectIdentifier], in coordinator: DbCoordinator) throws -> [ZoteroAnnotationEntity] {
        return try ZoteroChildItems.entities(type: ItemTypes.annotation, for: identifiers, in: coordinator, transform: ZoteroAnnotationEntity.init)
    }

    private static func identifiers(of items: Results<RItem>) -> [LibraryObjectIdentifier] {
        return items.map({ LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: $0.key) })
    }
}

#endif
