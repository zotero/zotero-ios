//
//  IndexedContent.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import CryptoKit
import Foundation

import RealmSwift

/// Reads the content of My Library which belongs to the Spotlight index.
enum IndexedContent {
    enum Kind: String, CaseIterable, Codable, Sendable {
        case collection, item, note, annotation
    }

    /// Fingerprints of indexed objects by their keys. A fingerprint changes whenever the indexed content of its object could have changed.
    static func fingerprints(of kind: Kind, in coordinator: DbCoordinator) throws -> [String: Int] {
        switch kind {
        case .collection:
            let collections = try ZoteroCollectionQuery.collections(in: coordinator)
            return Dictionary(collections.map({ ($0.id.key, fingerprint(of: [$0.name, String($0.hasUniqueName)] + $0.parentNames)) }), uniquingKeysWith: { first, _ in first })

        case .item:
            // Standalone notes are indexed only as notes.
            let request = ReadItemsDbRequest(collectionId: .custom(.all), libraryId: .custom(.myLibrary))
            return fingerprints(of: try coordinator.perform(request: request).filter(.item(notTypeIn: [ItemTypes.note])))

        case .note:
            return fingerprints(of: try coordinator.perform(request: ReadAvailableItemsDbRequest(type: ItemTypes.note, libraryId: .custom(.myLibrary))))

        case .annotation:
            // Annotations without any text, such as drawings, can't be searched for.
            let predicate = NSCompoundPredicate(orPredicateWithSubpredicates: [
                NSPredicate(format: "htmlFreeContent != nil and htmlFreeContent != \"\""),
                NSPredicate(format: "tags.@count > 0"),
                NSPredicate(format: "subquery(fields, $field, $field.key = %@ and $field.value != \"\").@count > 0", FieldKeys.Item.Annotation.text)
            ])
            let request = ReadAvailableItemsDbRequest(type: ItemTypes.annotation, libraryId: .custom(.myLibrary))
            return fingerprints(of: try coordinator.perform(request: request).filter(predicate))
        }
    }

    @Sendable static func collections(for keys: Set<String>, in coordinator: DbCoordinator) throws -> [ZoteroCollectionEntity] {
        return try ZoteroCollectionQuery.collections(in: coordinator).filter({ keys.contains($0.id.key) })
    }

    @Sendable static func items(for keys: Set<String>, in coordinator: DbCoordinator) throws -> [ZoteroItemEntity] {
        let collections = try ZoteroItemQuery.collections(in: coordinator)
        return Array(try ZoteroItemQuery.items(for: identifiers(for: keys), transform: { ZoteroItemEntity(item: $0, collections: collections) }, in: coordinator).values)
    }

    @Sendable static func notes(for keys: Set<String>, in coordinator: DbCoordinator) throws -> [ZoteroNoteEntity] {
        return try ZoteroChildItems.entities(type: ItemTypes.note, for: identifiers(for: keys), in: coordinator, transform: ZoteroNoteEntity.init)
    }

    @Sendable static func annotations(for keys: Set<String>, in coordinator: DbCoordinator) throws -> [ZoteroAnnotationEntity] {
        return try ZoteroChildItems.entities(type: ItemTypes.annotation, for: identifiers(for: keys), in: coordinator, transform: ZoteroAnnotationEntity.init)
    }

    /// Reports only changes which can affect fingerprints.
    static func observe(in coordinator: DbCoordinator, onChange: @escaping () -> Void) throws -> [NotificationToken] {
        let items = try coordinator.perform(request: ReadLibraryObjectsDbRequest<RItem>())
        let collections = try coordinator.perform(request: ReadLibraryObjectsDbRequest<RCollection>())
        return [
            items.observe(keyPaths: ["version", "changes", "syncState", "deleted", "trash", "effectiveLastRead"]) { change in
                guard case .update = change else { return }
                onChange()
            },
            collections.observe(keyPaths: ["name", "parentKey", "syncState", "deleted", "trash"]) { change in
                guard case .update = change else { return }
                onChange()
            }
        ]
    }

    private static func identifiers(for keys: Set<String>) -> [LibraryObjectIdentifier] {
        return keys.map({ LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: $0) })
    }

    private static func fingerprints(of items: Results<RItem>) -> [String: Int] {
        return items.reduce(into: [:]) { fingerprints, item in
            // Each local change has its own identifier, changes from sync have a new version.
            fingerprints[item.key] = fingerprint(of: [
                String(item.version),
                item.changes.last?.identifier ?? "",
                String(item.effectiveLastRead?.timeIntervalSince1970 ?? 0),
                item.parent?.displayTitle ?? "",
                item.parent?.parent?.displayTitle ?? ""
            ])
        }
    }

    /// `Hasher` can't be used, because its values are different in each launch.
    private static func fingerprint(of values: [String]) -> Int {
        let digest = SHA256.hash(data: Data(values.joined(separator: "\u{0}").utf8))
        return digest.withUnsafeBytes({ $0.loadUnaligned(as: Int.self) })
    }
}

private struct ReadLibraryObjectsDbRequest<Obj: Object>: DbResponseRequest {
    typealias Response = Results<Obj>

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> Results<Obj> {
        return database.objects(Obj.self).filter(.library(with: .custom(.myLibrary)))
    }
}

#endif
