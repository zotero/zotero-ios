//
//  ZoteroItemQuery.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import Foundation

struct ZoteroItemQuery: EntityQuery {
    enum Filter {
        case predicate(NSPredicate)
        /// Needs database to find subcollections.
        case collection(key: String)
    }

    /// Large libraries have tens of thousands of items, which can't be all turned into entities.
    static let maxCount = 1000
    private static let suggestionCount = 20

    @Dependency private var session: IntentSession

    func entities(for identifiers: [LibraryObjectIdentifier]) async throws -> [ZoteroItemEntity] {
        return try await session.read { coordinator in
            let collections = try Self.collections(in: coordinator)
            let entities = try Self.items(for: identifiers, transform: { ZoteroItemEntity(item: $0, collections: collections) }, in: coordinator)
            return identifiers.compactMap({ entities[$0] })
        }
    }

    func displayRepresentations(for identifiers: [LibraryObjectIdentifier]) async throws -> [LibraryObjectIdentifier: DisplayRepresentation] {
        let labels = try await session.read { coordinator in
            return try Self.items(for: identifiers, transform: ZoteroItemEntity.Label.init, in: coordinator)
        }
        return labels.mapValues({ $0.displayRepresentation })
    }

    func suggestedEntities() async throws -> [ZoteroItemEntity] {
        return try await session.read { coordinator in
            return try Self.items(sortType: ItemsSortType(field: .dateAdded, ascending: false), limit: Self.suggestionCount, in: coordinator)
        }
    }
}

extension ZoteroItemQuery: EntityStringQuery {
    func entities(matching string: String) async throws -> [ZoteroItemEntity] {
        return try await session.read { coordinator in
            return try Self.items(searchText: string, limit: Self.suggestionCount, in: coordinator)
        }
    }
}

extension ZoteroItemQuery: EntityPropertyQuery {
    static let properties = QueryProperties {
        Property(\ZoteroItemEntity.$title) {
            ContainsComparator { .predicate(.itemTitle(contains: $0)) }
            EqualToComparator { .predicate(.itemTitle(equalTo: $0)) }
        }
        Property(\ZoteroItemEntity.$creators) {
            ContainsComparator { .predicate(.itemCreator(matching: $0)) }
        }
        Property(\ZoteroItemEntity.$year) {
            EqualToComparator { .predicate(.itemYear($0)) }
            GreaterThanOrEqualToComparator { .predicate(.itemYear(from: $0, to: nil)) }
            LessThanOrEqualToComparator { .predicate(.itemYear(from: nil, to: $0)) }
            IsBetweenComparator { .predicate(.itemYear(from: $0, to: $1)) }
        }
        Property(\ZoteroItemEntity.$itemType) {
            EqualToComparator { .predicate(.item(type: $0.id)) }
            NotEqualToComparator { .predicate(.item(notTypeIn: [$0.id])) }
        }
        Property(\ZoteroItemEntity.$tags) {
            ContainsComparator { .predicate(.itemTag(named: $0.name)) }
        }
        Property(\ZoteroItemEntity.$collections) {
            ContainsComparator { .collection(key: $0.id.key) }
        }
        Property(\ZoteroItemEntity.$isDownloaded) {
            EqualToComparator { .predicate($0 ? .itemHasDownloadedFile : NSCompoundPredicate(notPredicateWithSubpredicate: .itemHasDownloadedFile)) }
        }
        Property(\ZoteroItemEntity.$dateAdded) {
            LessThanComparator { .predicate(NSPredicate(format: "dateAdded < %@", $0 as NSDate)) }
            GreaterThanComparator { .predicate(NSPredicate(format: "dateAdded > %@", $0 as NSDate)) }
            IsBetweenComparator { .predicate(NSPredicate(format: "dateAdded >= %@ and dateAdded <= %@", $0 as NSDate, $1 as NSDate)) }
        }
        Property(\ZoteroItemEntity.$dateModified) {
            LessThanComparator { .predicate(NSPredicate(format: "dateModified < %@", $0 as NSDate)) }
            GreaterThanComparator { .predicate(NSPredicate(format: "dateModified > %@", $0 as NSDate)) }
            IsBetweenComparator { .predicate(NSPredicate(format: "dateModified >= %@ and dateModified <= %@", $0 as NSDate, $1 as NSDate)) }
        }
    }

    static let sortingOptions = SortingOptions {
        SortableBy(\ZoteroItemEntity.$title)
        SortableBy(\ZoteroItemEntity.$creators)
        SortableBy(\ZoteroItemEntity.$year)
        SortableBy(\ZoteroItemEntity.$itemType)
        SortableBy(\ZoteroItemEntity.$dateAdded)
        SortableBy(\ZoteroItemEntity.$dateModified)
    }

    @available(iOS 17.0, *)
    static var findIntentDescription: IntentDescription? {
        return IntentDescription("app_intents.find_items.description", resultValueName: "app_intents.find_items.result")
    }

    func entities(matching comparators: [Filter], mode: ComparatorMode, sortedBy: [Sort<ZoteroItemEntity>], limit: Int?) async throws -> [ZoteroItemEntity] {
        nonisolated(unsafe) let filters = comparators
        let sortType = sortedBy.first.flatMap(Self.sortType) ?? .default
        return try await session.read { coordinator in
            return try Self.items(filters: filters, matchAll: mode == .and, sortType: sortType, limit: limit, in: coordinator)
        }
    }

    static func sortType(for sort: Sort<ZoteroItemEntity>) -> ItemsSortType? {
        let field: ItemsSortType.Field
        switch sort.by {
        case \.$title:
            field = .title

        case \.$creators:
            field = .creator

        case \.$year:
            field = .year

        case \.$itemType:
            field = .itemType

        case \.$dateAdded:
            field = .dateAdded

        case \.$dateModified:
            field = .dateModified

        default:
            return nil
        }
        return ItemsSortType(field: field, ascending: sort.order == .ascending)
    }
}

extension ZoteroItemQuery {
    static func items(
        searchText: String = "",
        filters: [Filter] = [],
        matchAll: Bool = true,
        sortType: ItemsSortType = .default,
        limit: Int? = nil,
        in coordinator: DbCoordinator
    ) throws -> [ZoteroItemEntity] {
        let searchComponents = searchText.split(whereSeparator: \.isWhitespace).map(String.init)
        let request = ReadItemsDbRequest(collectionId: .custom(.all), libraryId: .custom(.myLibrary), sortType: sortType, searchTextComponents: searchComponents)
        var results = try coordinator.perform(request: request)
        if !filters.isEmpty {
            let predicates = try filters.map({ try predicate(for: $0, in: coordinator) })
            results = results.filter(NSCompoundPredicate(type: matchAll ? .and : .or, subpredicates: predicates))
        }
        let collections = try collections(in: coordinator)
        return results.prefix(max(0, min(limit ?? maxCount, maxCount))).map({ ZoteroItemEntity(item: $0, collections: collections) })
    }

    private static func predicate(for filter: Filter, in coordinator: DbCoordinator) throws -> NSPredicate {
        switch filter {
        case .predicate(let predicate):
            return predicate

        case .collection(let key):
            let libraryId = LibraryIdentifier.custom(.myLibrary)
            let keys = try coordinator.perform(request: ReadDisplayedCollectionKeysDbRequest(collectionKey: key, libraryId: libraryId))
            return .items(forCollections: keys, libraryId: libraryId)
        }
    }

    private static func collections(in coordinator: DbCoordinator) throws -> [String: ZoteroCollectionEntity] {
        return Dictionary(try ZoteroCollectionQuery.collections(in: coordinator).map({ ($0.id.key, $0) }), uniquingKeysWith: { first, _ in first })
    }

    /// Items which are trashed, deleted or from other libraries are left out.
    static func items<Value>(
        for identifiers: [LibraryObjectIdentifier],
        transform: (RItem) -> Value,
        in coordinator: DbCoordinator
    ) throws -> [LibraryObjectIdentifier: Value] {
        let libraryId = LibraryIdentifier.custom(.myLibrary)
        let keys = Set(identifiers.filter({ $0.libraryId == libraryId }).map(\.key))
        let items = try coordinator.perform(request: ReadItemsDbRequest(collectionId: .custom(.all), libraryId: libraryId)).filter(.key(in: keys))
        return items.reduce(into: [:]) { values, item in
            values[LibraryObjectIdentifier(libraryId: libraryId, key: item.key)] = transform(item)
        }
    }
}

#endif
