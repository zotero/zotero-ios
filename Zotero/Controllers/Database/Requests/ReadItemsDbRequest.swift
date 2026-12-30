//
//  ReadItemsDbRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 11/02/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

struct ReadItemsDbRequest: DbResponseRequest {
    typealias Response = Results<RItem>

    let collectionId: CollectionIdentifier
    let libraryId: LibraryIdentifier
    let filters: [ItemsFilter]
    let sortType: ItemsSortType?
    let searchTextComponents: [String]

    var needsWrite: Bool { return false }

    init(collectionId: CollectionIdentifier, libraryId: LibraryIdentifier, filters: [ItemsFilter] = [], sortType: ItemsSortType? = nil, searchTextComponents: [String] = []) {
        self.collectionId = collectionId
        self.libraryId = libraryId
        self.filters = filters
        self.sortType = sortType
        self.searchTextComponents = searchTextComponents
    }

    func process(in database: Realm) throws -> Results<RItem> {
        var results: Results<RItem>

        if case .collection(let key) = collectionId {
            let keys = try ReadDisplayedCollectionKeysDbRequest(collectionKey: key, libraryId: libraryId).process(in: database)
            results = database.objects(RItem.self).filter(.items(forCollections: keys, libraryId: libraryId))
        } else {
            results = database.objects(RItem.self).filter(.items(for: collectionId, libraryId: libraryId))
        }
        // Apply search
        if !searchTextComponents.isEmpty {
            results = results.filter(.itemSearch(for: searchTextComponents))
        }
        // Apply filters
        for filter in filters {
            switch filter {
            case .downloadedFiles:
                results = results.filter(.itemHasDownloadedFile)

            case .tags(let tags):
                results = results.filter(NSCompoundPredicate(andPredicateWithSubpredicates: tags.map({ .itemTag(named: $0) })))
            }
        }
        // Sort if needed
        if case .custom(.recentlyRead) = collectionId {
            return results.sorted(by: [SortDescriptor(keyPath: "effectiveLastRead", ascending: false), SortDescriptor(keyPath: "sortTitle", ascending: true)])
        } else {
            return sortType.flatMap({ results.sorted(by: $0.descriptors) }) ?? results
        }
    }
}

struct ReadLibraryItemsDbRequest: DbResponseRequest {
    typealias Response = Results<RItem>

    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> Results<RItem> {
        return database.objects(RItem.self).filter(.items(for: libraryId))
    }
}

struct ReadCollectionItemsDbRequest: DbResponseRequest {
    typealias Response = Results<RItem>

    let collectionKey: String
    let libraryId: LibraryIdentifier
    let includeSubcollections: Bool
    let sortType: ItemsSortType

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> Results<RItem> {
        let keys = includeSubcollections ? database.selfAndSubcollectionKeys(for: collectionKey, libraryId: libraryId) : [collectionKey]
        return database.objects(RItem.self).filter(.items(forCollections: keys, libraryId: libraryId)).sorted(by: sortType.descriptors)
    }
}

/// Keys of collections whose items are shown in given collection. Includes subcollections if user chose to show their items.
struct ReadDisplayedCollectionKeysDbRequest: DbResponseRequest {
    typealias Response = Set<String>

    let collectionKey: String
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> Set<String> {
        return Defaults.shared.showSubcollectionItems ? database.selfAndSubcollectionKeys(for: collectionKey, libraryId: libraryId) : [collectionKey]
    }
}

/// Reads items of given type at any level, which are not in trash and don't have a parent in trash.
struct ReadAvailableItemsDbRequest: DbResponseRequest {
    typealias Response = Results<RItem>

    let type: String
    let libraryId: LibraryIdentifier

    var needsWrite: Bool { return false }

    func process(in database: Realm) throws -> Results<RItem> {
        return database.objects(RItem.self).filter(.availableItems(type: type, libraryId: libraryId))
    }
}
