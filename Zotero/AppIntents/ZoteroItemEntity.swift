//
//  ZoteroItemEntity.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import Foundation

struct ZoteroItemEntity: AppEntity, Equatable {
    /// The part of an item which is needed to show it, without reading its creators, tags and attachments.
    struct Label: Hashable, Sendable {
        let title: String
        let subtitle: String
        let iconName: String

        init(item: RItem) {
            let title = item.displayTitle.strippedRichTextTags
            self.title = title.isEmpty ? item.localizedType : title
            subtitle = [item.creatorSummary, item.hasParsedYear ? String(item.parsedYear) : nil].compactMap({ $0 }).joined(separator: ", ")
            iconName = ItemTypes.iconName(for: item.rawType)
        }

        var displayRepresentation: DisplayRepresentation {
            return DisplayRepresentation(title: "\(title)", subtitle: subtitle.isEmpty ? nil : "\(subtitle)", image: .init(named: iconName))
        }
    }

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "app_intents.item.name"
    static let defaultQuery = ZoteroItemQuery()

    let id: LibraryObjectIdentifier
    let label: Label
    let publicationTitle: String?
    let doi: String?
    let lastRead: Date?

    @Property(title: "app_intents.item.title")
    var title: String
    @Property(title: "app_intents.item.creators")
    var creators: [String]
    @Property(title: "app_intents.item.year")
    var year: Int?
    @Property(title: "app_intents.item.abstract")
    var abstract: String?
    @Property(title: "app_intents.item.item_type")
    var itemType: ZoteroItemTypeEntity
    @Property(title: "app_intents.item.tags")
    var tags: [ZoteroTagEntity]
    @Property(title: "app_intents.item.collections")
    var collections: [ZoteroCollectionEntity]
    @Property(title: "app_intents.item.downloaded")
    var isDownloaded: Bool
    @Property(title: "app_intents.item.date_added")
    var dateAdded: Date
    @Property(title: "app_intents.item.date_modified")
    var dateModified: Date

    var displayRepresentation: DisplayRepresentation {
        return label.displayRepresentation
    }

    init(item: RItem, collections: [String: ZoteroCollectionEntity]) {
        id = LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: item.key)
        label = Label(item: item)
        publicationTitle = item.publicationTitle
        doi = Self.value(of: FieldKeys.Item.doi, in: item)
        lastRead = item.effectiveLastRead
        title = label.title
        creators = item.creators.sorted(byKeyPath: "orderId").map({ creator in
            return creator.name.isEmpty ? [creator.firstName, creator.lastName].filter({ !$0.isEmpty }).joined(separator: " ") : creator.name
        })
        year = item.hasParsedYear ? item.parsedYear : nil
        abstract = Self.value(of: FieldKeys.Item.abstract, in: item)
        itemType = ZoteroItemTypeEntity(id: item.rawType, name: item.localizedType)
        tags = item.tagEntities
        self.collections = item.collections.sorted(byKeyPath: "sortName").compactMap({ collections[$0.key] })
        isDownloaded = item.fileDownloaded || item.children.contains(where: { $0.fileDownloaded })
        dateAdded = item.dateAdded
        dateModified = item.dateModified
    }

    private static func value(of key: String, in item: RItem) -> String? {
        return item.fields.filter(.key(key)).first.flatMap({ $0.value.isEmpty ? nil : $0.value })
    }

    static func == (lhs: ZoteroItemEntity, rhs: ZoteroItemEntity) -> Bool {
        return lhs.id == rhs.id
    }
}

#if compiler(>=6.4)
@available(iOS 27.0, *)
extension ZoteroItemEntity: SyncableEntity {}
#endif

#endif
