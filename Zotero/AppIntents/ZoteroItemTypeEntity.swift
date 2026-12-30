//
//  ZoteroItemTypeEntity.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents

struct ZoteroItemTypeEntity: AppEntity, Equatable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "app_intents.item_type.name"
    static let defaultQuery = ZoteroItemTypeQuery()

    /// Raw item type, independent of device language.
    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(name)", image: .init(named: ItemTypes.iconName(for: id)))
    }
}

struct ZoteroItemTypeQuery: EntityStringQuery {
    @Dependency private var session: IntentSession

    func entities(for identifiers: [String]) async throws -> [ZoteroItemTypeEntity] {
        let types = await session.itemTypes()
        return identifiers.compactMap({ id in types.first(where: { $0.id == id }) })
    }

    func entities(matching string: String) async throws -> [ZoteroItemTypeEntity] {
        return await session.itemTypes().filter({ $0.name.localizedStandardContains(string) })
    }

    func suggestedEntities() async throws -> [ZoteroItemTypeEntity] {
        return await session.itemTypes()
    }
}

#endif
