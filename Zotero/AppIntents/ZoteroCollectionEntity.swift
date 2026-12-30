//
//  ZoteroCollectionEntity.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import Foundation
import UIKit

struct ZoteroCollectionEntity: AppEntity, Equatable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "app_intents.collection.name"
    static let defaultQuery = ZoteroCollectionQuery()

    let id: LibraryObjectIdentifier
    let parentNames: [String]
    /// Pickers show only titles, so collections with the same name need parents in their title.
    let hasUniqueName: Bool

    @Property(title: "app_intents.collection.title")
    var name: String

    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(
            title: "\(hasUniqueName ? name : (parentNames + [name]).joined(separator: " / "))",
            subtitle: parentNames.isEmpty ? nil : "\(parentNames.joined(separator: " / "))",
            image: .init(data: Self.icon)
        )
    }

    /// Spotlight ignores tint of template images and doesn't show symbols.
    private static let icon: Data = {
        let image = Asset.Images.Cells.collection.image.withTintColor(Asset.Colors.zoteroBlue.color)
        return UIGraphicsImageRenderer(size: image.size).pngData { _ in image.draw(at: .zero) }
    }()

    init(key: String, name: String, parentNames: [String], hasUniqueName: Bool) {
        id = LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: key)
        self.parentNames = parentNames
        self.hasUniqueName = hasUniqueName
        self.name = name
    }

    static func == (lhs: ZoteroCollectionEntity, rhs: ZoteroCollectionEntity) -> Bool {
        return lhs.id == rhs.id
    }
}

struct ZoteroCollectionQuery: EnumerableEntityQuery {
    @available(iOS 17.0, *)
    static var findIntentDescription: IntentDescription? {
        return IntentDescription("app_intents.find_collections.description", resultValueName: "app_intents.find_collections.result")
    }

    @Dependency var session: IntentSession

    func allEntities() async throws -> [ZoteroCollectionEntity] {
        return try await session.read { try Self.collections(in: $0) }
    }

    func entities(for identifiers: [LibraryObjectIdentifier]) async throws -> [ZoteroCollectionEntity] {
        let collections = try await allEntities()
        return identifiers.compactMap({ id in collections.first(where: { $0.id == id }) })
    }

    /// The system shows these in Spotlight as actions of App Shortcuts. Pickers can still search in all collections.
    func suggestedEntities() async throws -> [ZoteroCollectionEntity] {
        return Defaults.shared.spotlightIndexEnabled ? try await allEntities() : []
    }
}

extension ZoteroCollectionQuery: EntityStringQuery {
    func entities(matching string: String) async throws -> [ZoteroCollectionEntity] {
        return try await allEntities().filter({ $0.name.localizedStandardContains(string) })
    }
}

extension ZoteroCollectionQuery {
    /// Collections which are trashed or from other libraries are left out.
    static func collections(in coordinator: DbCoordinator) throws -> [ZoteroCollectionEntity] {
        let collections = try coordinator.perform(request: ReadCollectionsDbRequest(libraryId: .custom(.myLibrary))).sorted(byKeyPath: "sortName")
        let nodes = collections.reduce(into: [String: (name: String, parentKey: String?)]()) { nodes, collection in
            nodes[collection.key] = (collection.name, collection.parentKey)
        }
        let nameCounts = collections.reduce(into: [String: Int]()) { counts, collection in
            counts[collection.sortName, default: 0] += 1
        }
        return collections.map({ collection in
            var parentNames: [String] = []
            var visitedKeys: Set<String> = [collection.key]
            var parentKey = collection.parentKey
            while let key = parentKey, let parent = nodes[key], visitedKeys.insert(key).inserted {
                parentNames.insert(parent.name, at: 0)
                parentKey = parent.parentKey
            }
            return ZoteroCollectionEntity(key: collection.key, name: collection.name, parentNames: parentNames, hasUniqueName: nameCounts[collection.sortName] == 1)
        })
    }
}

#if compiler(>=6.4)
@available(iOS 27.0, *)
extension ZoteroCollectionEntity: SyncableEntity {}
#endif

#endif
