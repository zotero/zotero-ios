//
//  ZoteroAnnotationEntity.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import Foundation

extension AnnotationType: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "app_intents.annotation_type.name"
    static let caseDisplayRepresentations: [AnnotationType: DisplayRepresentation] = [
        .note: "pdf.annotation_toolbar.note",
        .highlight: "pdf.annotation_toolbar.highlight",
        .image: "pdf.annotation_toolbar.image",
        .ink: "pdf.annotation_toolbar.ink",
        .underline: "pdf.annotation_toolbar.underline",
        .freeText: "pdf.annotation_toolbar.text"
    ]

    fileprivate var name: String {
        switch self {
        case .note:
            return L10n.Pdf.AnnotationToolbar.note

        case .highlight:
            return L10n.Pdf.AnnotationToolbar.highlight

        case .image:
            return L10n.Pdf.AnnotationToolbar.image

        case .ink:
            return L10n.Pdf.AnnotationToolbar.ink

        case .underline:
            return L10n.Pdf.AnnotationToolbar.underline

        case .freeText:
            return L10n.Pdf.AnnotationToolbar.text
        }
    }

    fileprivate var iconName: String {
        switch self {
        case .note:
            return Asset.Images.Annotations.noteLarge.name

        case .highlight:
            return Asset.Images.Annotations.highlightLarge.name

        case .image:
            return Asset.Images.Annotations.areaLarge.name

        case .ink:
            return Asset.Images.Annotations.inkLarge.name

        case .underline:
            return Asset.Images.Annotations.underlineLarge.name

        case .freeText:
            return Asset.Images.Annotations.textLarge.name
        }
    }
}

/// Colors offered by the readers. Annotations created elsewhere can have a different one.
enum ZoteroAnnotationColor: String, AppEnum {
    case yellow = "#ffd400"
    case red = "#ff6666"
    case green = "#5fb236"
    case blue = "#2ea8e5"
    case purple = "#a28ae5"
    case magenta = "#e56eee"
    case orange = "#f19837"
    case gray = "#aaaaaa"
    case black = "#000000"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "app_intents.annotation_color.name"
    static let caseDisplayRepresentations: [ZoteroAnnotationColor: DisplayRepresentation] = [
        .yellow: "app_intents.annotation_color.yellow",
        .red: "app_intents.annotation_color.red",
        .green: "app_intents.annotation_color.green",
        .blue: "app_intents.annotation_color.blue",
        .purple: "app_intents.annotation_color.purple",
        .magenta: "app_intents.annotation_color.magenta",
        .orange: "app_intents.annotation_color.orange",
        .gray: "app_intents.annotation_color.gray",
        .black: "app_intents.annotation_color.black"
    ]
}

struct ZoteroAnnotationEntity: AppEntity {
    struct Label: Hashable, Sendable {
        let text: String
        let comment: String
        let type: AnnotationType?
        let subtitle: String?

        init(item: RItem) {
            text = (item.fields.filter(.key(FieldKeys.Item.Annotation.text)).first?.value ?? "").strippedRichTextTags
            comment = item.htmlFreeContent ?? ""
            type = AnnotationType(rawValue: item.annotationType)
            subtitle = (item.parent?.parent ?? item.parent).map({ ZoteroItemEntity.Label(item: $0).title })
        }

        var displayRepresentation: DisplayRepresentation {
            let title = [text, comment].first(where: { !$0.isEmpty }) ?? type?.name ?? L10n.AppIntents.Annotation.name
            return DisplayRepresentation(title: "\(title)", subtitle: subtitle.flatMap({ "\($0)" }), image: type.flatMap({ .init(named: $0.iconName) }))
        }
    }

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "app_intents.annotation.name"
    static let defaultQuery = ZoteroAnnotationQuery()

    let id: LibraryObjectIdentifier
    let label: Label

    @Property(title: "app_intents.annotation.text")
    var text: String
    @Property(title: "app_intents.annotation.comment")
    var comment: String
    @Property(title: "app_intents.annotation.type")
    var type: AnnotationType?
    @Property(title: "app_intents.annotation.color")
    var color: ZoteroAnnotationColor?
    @Property(title: "app_intents.annotation.page")
    var page: String?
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
        text = label.text
        comment = label.comment
        type = label.type
        color = (item.fields.filter(.key(FieldKeys.Item.Annotation.color)).first?.value.lowercased()).flatMap(ZoteroAnnotationColor.init)
        page = item.fields.filter(.key(FieldKeys.Item.Annotation.pageLabel)).first.flatMap({ $0.value.isEmpty ? nil : $0.value })
        self.item = parents.entity(for: item.parent?.parent ?? item.parent)
        tags = item.tagEntities
        dateAdded = item.dateAdded
        dateModified = item.dateModified
    }
}

struct ZoteroAnnotationQuery: EntityQuery {
    @Dependency private var session: IntentSession

    func entities(for identifiers: [LibraryObjectIdentifier]) async throws -> [ZoteroAnnotationEntity] {
        return try await session.read { coordinator in
            return try ZoteroChildItems.entities(type: ItemTypes.annotation, for: identifiers, in: coordinator, transform: ZoteroAnnotationEntity.init)
        }
    }

    func displayRepresentations(for identifiers: [LibraryObjectIdentifier]) async throws -> [LibraryObjectIdentifier: DisplayRepresentation] {
        let labels = try await session.read { coordinator in
            return try ZoteroChildItems.values(type: ItemTypes.annotation, for: identifiers, in: coordinator, transform: ZoteroAnnotationEntity.Label.init)
        }
        return labels.mapValues({ $0.displayRepresentation })
    }

    func suggestedEntities() async throws -> [ZoteroAnnotationEntity] {
        return try await session.read { coordinator in
            let sorting = ZoteroChildItems.Sorting(keyPath: "dateAdded", ascending: false)
            return try Self.entities(sortedBy: [sorting], limit: ZoteroChildItems.suggestionCount, in: coordinator)
        }
    }
}

extension ZoteroAnnotationQuery: EntityStringQuery {
    func entities(matching string: String) async throws -> [ZoteroAnnotationEntity] {
        return try await session.read { coordinator in
            return try Self.entities(predicate: ZoteroChildItems.searchPredicate(for: string), limit: ZoteroChildItems.suggestionCount, in: coordinator)
        }
    }
}

extension ZoteroAnnotationQuery: EntityPropertyQuery {
    static let properties = QueryProperties {
        Property(\ZoteroAnnotationEntity.$text) {
            ContainsComparator { NSPredicate.itemField(FieldKeys.Item.Annotation.text, contains: $0) }
        }
        Property(\ZoteroAnnotationEntity.$comment) {
            ContainsComparator { NSPredicate(format: "htmlFreeContent contains[c] %@", $0) }
        }
        Property(\ZoteroAnnotationEntity.$type) {
            EqualToComparator { NSPredicate(format: "annotationType = %@", $0?.rawValue ?? "") }
        }
        Property(\ZoteroAnnotationEntity.$color) {
            EqualToComparator { NSPredicate.itemField(FieldKeys.Item.Annotation.color, equalTo: $0?.rawValue ?? "") }
        }
        Property(\ZoteroAnnotationEntity.$page) {
            EqualToComparator { NSPredicate.itemField(FieldKeys.Item.Annotation.pageLabel, equalTo: $0 ?? "") }
        }
        Property(\ZoteroAnnotationEntity.$tags) {
            ContainsComparator { NSPredicate.itemTag(named: $0.name) }
        }
        Property(\ZoteroAnnotationEntity.$item) {
            EqualToComparator { $0.map({ NSPredicate.item(descendantOf: $0.id.key) }) ?? NSPredicate(format: "parent = nil") }
        }
        Property(\ZoteroAnnotationEntity.$dateAdded) {
            LessThanComparator { NSPredicate(format: "dateAdded < %@", $0 as NSDate) }
            GreaterThanComparator { NSPredicate(format: "dateAdded > %@", $0 as NSDate) }
            IsBetweenComparator { NSPredicate(format: "dateAdded >= %@ and dateAdded <= %@", $0 as NSDate, $1 as NSDate) }
        }
        Property(\ZoteroAnnotationEntity.$dateModified) {
            LessThanComparator { NSPredicate(format: "dateModified < %@", $0 as NSDate) }
            GreaterThanComparator { NSPredicate(format: "dateModified > %@", $0 as NSDate) }
            IsBetweenComparator { NSPredicate(format: "dateModified >= %@ and dateModified <= %@", $0 as NSDate, $1 as NSDate) }
        }
    }

    static let sortingOptions = SortingOptions {
        SortableBy(\ZoteroAnnotationEntity.$dateAdded)
        SortableBy(\ZoteroAnnotationEntity.$dateModified)
    }

    @available(iOS 17.0, *)
    static var findIntentDescription: IntentDescription? {
        return IntentDescription("app_intents.find_annotations.description", resultValueName: "app_intents.find_annotations.result")
    }

    func entities(matching comparators: [NSPredicate], mode: ComparatorMode, sortedBy: [Sort<ZoteroAnnotationEntity>], limit: Int?) async throws -> [ZoteroAnnotationEntity] {
        nonisolated(unsafe) let predicate = ZoteroChildItems.predicate(from: comparators, matchAll: mode == .and)
        let sorting = sortedBy.first.flatMap(Self.sorting).flatMap({ [$0] }) ?? Self.defaultSorting
        return try await session.read { coordinator in
            return try Self.entities(predicate: predicate, sortedBy: sorting, limit: limit, in: coordinator)
        }
    }

    private static func sorting(for sort: Sort<ZoteroAnnotationEntity>) -> ZoteroChildItems.Sorting? {
        let keyPath: String
        switch sort.by {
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

extension ZoteroAnnotationQuery {
    /// Order in which annotations appear in their document.
    static let defaultSorting = [
        ZoteroChildItems.Sorting(keyPath: "parent.parent.sortTitle", ascending: true),
        ZoteroChildItems.Sorting(keyPath: "parent.key", ascending: true),
        ZoteroChildItems.Sorting(keyPath: "annotationSortIndex", ascending: true)
    ]

    static func entities(
        predicate: NSPredicate? = nil,
        sortedBy sorting: [ZoteroChildItems.Sorting] = defaultSorting,
        limit: Int? = nil,
        in coordinator: DbCoordinator
    ) throws -> [ZoteroAnnotationEntity] {
        return try ZoteroChildItems.entities(type: ItemTypes.annotation, predicate: predicate, sortedBy: sorting, limit: limit, in: coordinator, transform: ZoteroAnnotationEntity.init)
    }
}

#if compiler(>=6.4)
@available(iOS 27.0, *)
extension ZoteroAnnotationEntity: SyncableEntity {}
#endif

#endif
