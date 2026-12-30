//
//  ZoteroTagEntity.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import Foundation

struct ZoteroTagEntity: AppEntity, Equatable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "app_intents.tag.name"
    static let defaultQuery = ZoteroTagQuery()

    /// Tags don't have a key, they are identified by their name.
    let id: LibraryObjectIdentifier

    var name: String {
        return id.key
    }

    var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(name)", image: .init(systemName: "tag"))
    }

    init(name: String) {
        id = LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: name)
    }
}

struct ZoteroTagQuery: EntityStringQuery {
    /// Automatic tags can add up to tens of thousands.
    static let maxCount = 200

    @Dependency private var session: IntentSession

    func entities(for identifiers: [LibraryObjectIdentifier]) async throws -> [ZoteroTagEntity] {
        return try await session.read { try Self.tags(for: identifiers, in: $0) }
    }

    func entities(matching string: String) async throws -> [ZoteroTagEntity] {
        return try await session.read { try Self.tags(matching: string, in: $0) }
    }

    func suggestedEntities() async throws -> [ZoteroTagEntity] {
        return try await session.read { try Self.tags(in: $0) }
    }
}

extension ZoteroTagQuery {
    /// Colored tags are first, followed by emoji tags, the same way as in tag filter.
    static func tags(matching text: String = "", in coordinator: DbCoordinator) throws -> [ZoteroTagEntity] {
        var tags = try coordinator.perform(request: ReadTagPickerTagsDbRequest(libraryId: .custom(.myLibrary)))
        if !text.isEmpty {
            tags = tags.filter(NSPredicate(format: "sortName contains[c] %@", RTag.sortName(from: text)))
        }
        let colored = tags.filter("color != %@", "").sorted(byKeyPath: "order")
        let emoji = tags.filter("color = %@ and emojiGroup != nil", "").sorted(byKeyPath: "sortName")
        let other = tags.filter("color = %@ and emojiGroup = nil", "").sorted(byKeyPath: "sortName")
        let names = [colored, emoji, other].flatMap({ $0.prefix(maxCount).map(\.name) })
        return names.prefix(maxCount).map(ZoteroTagEntity.init)
    }

    static func tags(for identifiers: [LibraryObjectIdentifier], in coordinator: DbCoordinator) throws -> [ZoteroTagEntity] {
        let libraryId = LibraryIdentifier.custom(.myLibrary)
        let names = identifiers.filter({ $0.libraryId == libraryId }).map(\.key)
        let existing = Set(try coordinator.perform(request: ReadTagPickerTagsDbRequest(libraryId: libraryId)).filter(.name(in: names)).map(\.name))
        return names.filter({ existing.contains($0) }).map(ZoteroTagEntity.init)
    }
}

extension RItem {
    var tagEntities: [ZoteroTagEntity] {
        return tags.compactMap({ $0.tag?.name }).sorted().map(ZoteroTagEntity.init)
    }
}

#endif
