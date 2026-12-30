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
    /// Large libraries have tens of thousands of items, which can't be all turned into entities.
    static let maxCount = 1000
    private static let suggestionCount = 20

    @Dependency private var session: IntentSession

    func entities(for identifiers: [LibraryObjectIdentifier]) async throws -> [ZoteroItemEntity] {
        return try await session.read { coordinator in
            let entities = try Self.items(for: identifiers, transform: ZoteroItemEntity.init, in: coordinator)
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
            ContainsComparator { NSPredicate.itemTitle(contains: $0) }
            EqualToComparator { NSPredicate.itemTitle(equalTo: $0) }
        }
        Property(\ZoteroItemEntity.$creators) {
            ContainsComparator { NSPredicate.itemCreator(matching: $0) }
        }
        Property(\ZoteroItemEntity.$year) {
            EqualToComparator { NSPredicate.itemYear($0) }
            GreaterThanOrEqualToComparator { NSPredicate.itemYear(from: $0, to: nil) }
            LessThanOrEqualToComparator { NSPredicate.itemYear(from: nil, to: $0) }
            IsBetweenComparator { NSPredicate.itemYear(from: $0, to: $1) }
        }
        Property(\ZoteroItemEntity.$itemType) {
            EqualToComparator { NSPredicate.item(type: $0.id) }
            NotEqualToComparator { NSPredicate.item(notTypeIn: [$0.id]) }
        }
        Property(\ZoteroItemEntity.$tags) {
            ContainsComparator { NSPredicate.itemTag(named: $0) }
        }
        Property(\ZoteroItemEntity.$isDownloaded) {
            EqualToComparator { $0 ? NSPredicate.itemHasDownloadedFile : NSCompoundPredicate(notPredicateWithSubpredicate: .itemHasDownloadedFile) }
        }
        Property(\ZoteroItemEntity.$dateAdded) {
            LessThanComparator { NSPredicate(format: "dateAdded < %@", $0 as NSDate) }
            GreaterThanComparator { NSPredicate(format: "dateAdded > %@", $0 as NSDate) }
            IsBetweenComparator { NSPredicate(format: "dateAdded >= %@ and dateAdded <= %@", $0 as NSDate, $1 as NSDate) }
        }
        Property(\ZoteroItemEntity.$dateModified) {
            LessThanComparator { NSPredicate(format: "dateModified < %@", $0 as NSDate) }
            GreaterThanComparator { NSPredicate(format: "dateModified > %@", $0 as NSDate) }
            IsBetweenComparator { NSPredicate(format: "dateModified >= %@ and dateModified <= %@", $0 as NSDate, $1 as NSDate) }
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

    func entities(matching comparators: [NSPredicate], mode: ComparatorMode, sortedBy: [Sort<ZoteroItemEntity>], limit: Int?) async throws -> [ZoteroItemEntity] {
        nonisolated(unsafe) let predicate: NSPredicate?
        if comparators.isEmpty {
            predicate = nil
        } else {
            predicate = NSCompoundPredicate(type: mode == .and ? .and : .or, subpredicates: comparators)
        }
        let sortType = sortedBy.first.flatMap(Self.sortType) ?? .default
        return try await session.read { coordinator in
            return try Self.items(predicate: predicate, sortType: sortType, limit: limit, in: coordinator)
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
        predicate: NSPredicate? = nil,
        sortType: ItemsSortType = .default,
        limit: Int? = nil,
        in coordinator: DbCoordinator
    ) throws -> [ZoteroItemEntity] {
        let searchComponents = searchText.split(whereSeparator: \.isWhitespace).map(String.init)
        let request = ReadItemsDbRequest(collectionId: .custom(.all), libraryId: .custom(.myLibrary), sortType: sortType, searchTextComponents: searchComponents)
        var results = try coordinator.perform(request: request)
        if let predicate {
            results = results.filter(predicate)
        }
        return results.prefix(max(0, min(limit ?? maxCount, maxCount))).map(ZoteroItemEntity.init)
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
