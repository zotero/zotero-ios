//
//  ZoteroNoteEntity.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import Foundation

struct ZoteroNoteEntity: AppEntity {
    struct Label: Hashable, Sendable {
        let title: String
        let subtitle: String?

        init(item: RItem) {
            title = item.displayTitle.isEmpty ? item.localizedType : item.displayTitle
            subtitle = item.parent.map({ ZoteroItemEntity.Label(item: $0).title })
        }

        var displayRepresentation: DisplayRepresentation {
            return DisplayRepresentation(title: "\(title)", subtitle: subtitle.flatMap({ "\($0)" }), image: .init(named: Asset.Images.ItemTypes.note.name))
        }
    }

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "app_intents.note.name"
    static let defaultQuery = ZoteroNoteQuery()

    let id: LibraryObjectIdentifier
    let label: Label

    @Property(title: "app_intents.item.title")
    var title: String
    @Property(title: "app_intents.note.text")
    var text: String
    @Property(title: "app_intents.child.item")
    var item: ZoteroItemEntity?
    @Property(title: "app_intents.item.tags")
    var tags: [ZoteroTagEntity]
    @Property(title: "app_intents.item.date_added")
    var dateAdded: Date
    @Property(title: "app_intents.item.date_modified")
    var dateModified: Date

    var displayRepresentation: DisplayRepresentation {
        return label.displayRepresentation
    }

    init(item: RItem, parents: ZoteroChildItems.Parents) {
        id = LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: item.key)
        label = Label(item: item)
        title = label.title
        text = item.fields.filter(.key(FieldKeys.Item.note)).first?.value.plainTextFromHtml ?? ""
        self.item = parents.entity(for: item.parent)
        tags = item.tagEntities
        dateAdded = item.dateAdded
        dateModified = item.dateModified
    }
}

struct ZoteroNoteQuery: EntityQuery {
    @Dependency private var session: IntentSession

    func entities(for identifiers: [LibraryObjectIdentifier]) async throws -> [ZoteroNoteEntity] {
        return try await session.read { coordinator in
            return try ZoteroChildItems.entities(type: ItemTypes.note, for: identifiers, in: coordinator, transform: ZoteroNoteEntity.init)
        }
    }

    func displayRepresentations(for identifiers: [LibraryObjectIdentifier]) async throws -> [LibraryObjectIdentifier: DisplayRepresentation] {
        let labels = try await session.read { coordinator in
            return try ZoteroChildItems.values(type: ItemTypes.note, for: identifiers, in: coordinator, transform: ZoteroNoteEntity.Label.init)
        }
        return labels.mapValues({ $0.displayRepresentation })
    }

    func suggestedEntities() async throws -> [ZoteroNoteEntity] {
        return try await session.read { coordinator in
            let sorting = ZoteroChildItems.Sorting(keyPath: "dateAdded", ascending: false)
            return try Self.entities(sortedBy: [sorting], limit: ZoteroChildItems.suggestionCount, in: coordinator)
        }
    }
}

extension ZoteroNoteQuery: EntityStringQuery {
    func entities(matching string: String) async throws -> [ZoteroNoteEntity] {
        return try await session.read { coordinator in
            return try Self.entities(predicate: ZoteroChildItems.searchPredicate(for: string), limit: ZoteroChildItems.suggestionCount, in: coordinator)
        }
    }
}

extension ZoteroNoteQuery: EntityPropertyQuery {
    static let properties = QueryProperties {
        Property(\ZoteroNoteEntity.$title) {
            ContainsComparator { NSPredicate.itemTitle(contains: $0) }
            EqualToComparator { NSPredicate.itemTitle(equalTo: $0) }
        }
        Property(\ZoteroNoteEntity.$text) {
            ContainsComparator { NSPredicate(format: "htmlFreeContent contains[c] %@", $0) }
        }
        Property(\ZoteroNoteEntity.$tags) {
            ContainsComparator { NSPredicate.itemTag(named: $0.name) }
        }
        Property(\ZoteroNoteEntity.$item) {
            EqualToComparator { $0.map({ NSPredicate.item(descendantOf: $0.id.key) }) ?? NSPredicate(format: "parent = nil") }
        }
        Property(\ZoteroNoteEntity.$dateAdded) {
            LessThanComparator { NSPredicate(format: "dateAdded < %@", $0 as NSDate) }
            GreaterThanComparator { NSPredicate(format: "dateAdded > %@", $0 as NSDate) }
            IsBetweenComparator { NSPredicate(format: "dateAdded >= %@ and dateAdded <= %@", $0 as NSDate, $1 as NSDate) }
        }
        Property(\ZoteroNoteEntity.$dateModified) {
            LessThanComparator { NSPredicate(format: "dateModified < %@", $0 as NSDate) }
            GreaterThanComparator { NSPredicate(format: "dateModified > %@", $0 as NSDate) }
            IsBetweenComparator { NSPredicate(format: "dateModified >= %@ and dateModified <= %@", $0 as NSDate, $1 as NSDate) }
        }
    }

    static let sortingOptions = SortingOptions {
        SortableBy(\ZoteroNoteEntity.$title)
        SortableBy(\ZoteroNoteEntity.$dateAdded)
        SortableBy(\ZoteroNoteEntity.$dateModified)
    }

    @available(iOS 17.0, *)
    static var findIntentDescription: IntentDescription? {
        return IntentDescription("app_intents.find_notes.description", resultValueName: "app_intents.find_notes.result")
    }

    func entities(matching comparators: [NSPredicate], mode: ComparatorMode, sortedBy: [Sort<ZoteroNoteEntity>], limit: Int?) async throws -> [ZoteroNoteEntity] {
        nonisolated(unsafe) let predicate = ZoteroChildItems.predicate(from: comparators, matchAll: mode == .and)
        let sorting = sortedBy.first.flatMap(Self.sorting).flatMap({ [$0] }) ?? Self.defaultSorting
        return try await session.read { coordinator in
            return try Self.entities(predicate: predicate, sortedBy: sorting, limit: limit, in: coordinator)
        }
    }

    private static func sorting(for sort: Sort<ZoteroNoteEntity>) -> ZoteroChildItems.Sorting? {
        let keyPath: String
        switch sort.by {
        case \.$title:
            keyPath = "sortTitle"

        case \.$dateAdded:
            keyPath = "dateAdded"

        case \.$dateModified:
            keyPath = "dateModified"

        default:
            return nil
        }
        return ZoteroChildItems.Sorting(keyPath: keyPath, ascending: sort.order == .ascending)
    }
}

extension ZoteroNoteQuery {
    static let defaultSorting = [ZoteroChildItems.Sorting(keyPath: "sortTitle", ascending: true)]

    static func entities(
        predicate: NSPredicate? = nil,
        sortedBy sorting: [ZoteroChildItems.Sorting] = defaultSorting,
        limit: Int? = nil,
        in coordinator: DbCoordinator
    ) throws -> [ZoteroNoteEntity] {
        return try ZoteroChildItems.entities(type: ItemTypes.note, predicate: predicate, sortedBy: sorting, limit: limit, in: coordinator, transform: ZoteroNoteEntity.init)
    }
}

#if compiler(>=6.4)
@available(iOS 27.0, *)
extension ZoteroNoteEntity: SyncableEntity {}
#endif

#endif
