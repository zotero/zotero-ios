//
//  ZoteroChildItems.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import Foundation

import RealmSwift

/// Reads items which can have a parent item: attachments, notes and annotations.
enum ZoteroChildItems {
    /// Creates entities of parent items, which are often shared by many children.
    final class Parents {
        private let collections: [String: ZoteroCollectionEntity]
        private var entities: [String: ZoteroItemEntity] = [:]

        fileprivate init(collections: [String: ZoteroCollectionEntity]) {
            self.collections = collections
        }

        func entity(for item: RItem?) -> ZoteroItemEntity? {
            guard let item else { return nil }
            if let entity = entities[item.key] {
                return entity
            }
            let entity = ZoteroItemEntity(item: item, collections: collections)
            entities[item.key] = entity
            return entity
        }
    }

    struct Sorting: Sendable {
        let keyPath: String
        let ascending: Bool
    }

    static let maxCount = ZoteroItemQuery.maxCount
    static let suggestionCount = 20

    static func entities<Entity>(
        type: String,
        predicate: NSPredicate? = nil,
        sortedBy sorting: [Sorting],
        limit: Int? = nil,
        in coordinator: DbCoordinator,
        transform: (RItem, Parents) -> Entity
    ) throws -> [Entity] {
        var items = try coordinator.perform(request: ReadAvailableItemsDbRequest(type: type, libraryId: .custom(.myLibrary)))
        if let predicate {
            items = items.filter(predicate)
        }
        let parents = Parents(collections: try ZoteroItemQuery.collections(in: coordinator))
        return items.sorted(by: sorting.map({ SortDescriptor(keyPath: $0.keyPath, ascending: $0.ascending) })).prefix(max(0, min(limit ?? maxCount, maxCount))).map({ transform($0, parents) })
    }

    /// Items which are trashed, deleted or from other libraries are left out.
    static func values<Value>(
        type: String,
        for identifiers: [LibraryObjectIdentifier],
        in coordinator: DbCoordinator,
        transform: (RItem) -> Value
    ) throws -> [LibraryObjectIdentifier: Value] {
        let libraryId = LibraryIdentifier.custom(.myLibrary)
        let keys = Set(identifiers.filter({ $0.libraryId == libraryId }).map(\.key))
        let items = try coordinator.perform(request: ReadAvailableItemsDbRequest(type: type, libraryId: libraryId)).filter(.key(in: keys))
        return items.reduce(into: [:]) { values, item in
            values[LibraryObjectIdentifier(libraryId: libraryId, key: item.key)] = transform(item)
        }
    }

    static func entities<Entity>(
        type: String,
        for identifiers: [LibraryObjectIdentifier],
        in coordinator: DbCoordinator,
        transform: (RItem, Parents) -> Entity
    ) throws -> [Entity] {
        let parents = Parents(collections: try ZoteroItemQuery.collections(in: coordinator))
        let entities = try values(type: type, for: identifiers, in: coordinator, transform: { transform($0, parents) })
        return identifiers.compactMap({ entities[$0] })
    }

    static func predicate(from predicates: [NSPredicate], matchAll: Bool) -> NSPredicate? {
        return predicates.isEmpty ? nil : NSCompoundPredicate(type: matchAll ? .and : .or, subpredicates: predicates)
    }

    static func searchPredicate(for text: String) -> NSPredicate {
        return .childItemSearch(for: text.split(whereSeparator: \.isWhitespace).map(String.init))
    }
}

#endif
