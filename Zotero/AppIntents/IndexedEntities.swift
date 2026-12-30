//
//  IndexedEntities.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import CoreSpotlight
import UIKit

@available(iOS 18.0, *)
extension ZoteroItemEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.contentDescription = label.subtitle
        attributes.thumbnailData = SpotlightIcon.data(named: label.iconName)
        attributes.textContent = abstract
        attributes.keywords = tags.map(\.name) + [doi].compactMap({ $0 })
        attributes.authors = creators.map({ CSPerson(displayName: $0, handles: [], handleIdentifier: "") })
        attributes.containerTitle = publicationTitle
        attributes.lastUsedDate = lastRead
        attributes.addedDate = dateAdded
        attributes.contentModificationDate = dateModified
        return attributes
    }
}

@available(iOS 18.0, *)
extension ZoteroCollectionEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.contentDescription = parentNames.isEmpty ? nil : parentNames.joined(separator: " / ")
        return attributes
    }
}

@available(iOS 18.0, *)
extension ZoteroNoteEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.contentDescription = label.subtitle
        attributes.thumbnailData = SpotlightIcon.data(named: Asset.Images.ItemTypes.note.name)
        attributes.textContent = text
        attributes.keywords = tags.map(\.name)
        attributes.containerTitle = item?.title
        attributes.addedDate = dateAdded
        attributes.contentModificationDate = dateModified
        return attributes
    }
}

@available(iOS 18.0, *)
extension ZoteroAnnotationEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.contentDescription = label.subtitle
        attributes.thumbnailData = label.type.flatMap({ SpotlightIcon.data(named: $0.iconName, colorHex: (color ?? .gray).rawValue) })
        attributes.textContent = [text, comment].filter({ !$0.isEmpty }).joined(separator: "\n")
        attributes.keywords = tags.map(\.name)
        attributes.containerTitle = item?.title
        attributes.addedDate = dateAdded
        attributes.contentModificationDate = dateModified
        return attributes
    }
}

#if compiler(>=6.4)
@available(iOS 27.0, *)
extension ZoteroItemQuery: IndexedEntityQuery {
    func reindexEntities(for identifiers: [LibraryObjectIdentifier], indexDescription: CSSearchableIndexDescription) async throws {
        try await session.spotlightIndexController?.reindex(identifiers.map(\.key), of: .item)
    }

    func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws {
        try await session.spotlightIndexController?.reindexAll(of: .item)
    }
}

@available(iOS 27.0, *)
extension ZoteroCollectionQuery: IndexedEntityQuery {
    func reindexEntities(for identifiers: [LibraryObjectIdentifier], indexDescription: CSSearchableIndexDescription) async throws {
        try await session.spotlightIndexController?.reindex(identifiers.map(\.key), of: .collection)
    }

    func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws {
        try await session.spotlightIndexController?.reindexAll(of: .collection)
    }
}

@available(iOS 27.0, *)
extension ZoteroNoteQuery: IndexedEntityQuery {
    func reindexEntities(for identifiers: [LibraryObjectIdentifier], indexDescription: CSSearchableIndexDescription) async throws {
        try await session.spotlightIndexController?.reindex(identifiers.map(\.key), of: .note)
    }

    func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws {
        try await session.spotlightIndexController?.reindexAll(of: .note)
    }
}

@available(iOS 27.0, *)
extension ZoteroAnnotationQuery: IndexedEntityQuery {
    func reindexEntities(for identifiers: [LibraryObjectIdentifier], indexDescription: CSSearchableIndexDescription) async throws {
        try await session.spotlightIndexController?.reindex(identifiers.map(\.key), of: .annotation)
    }

    func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws {
        try await session.spotlightIndexController?.reindexAll(of: .annotation)
    }
}
#endif

/// Spotlight shows neither named images of display representations nor tint of template images.
private enum SpotlightIcon {
    private static let cache = NSCache<NSString, NSData>()

    static func data(named name: String, colorHex: String? = nil) -> Data? {
        let key = (name + (colorHex ?? "")) as NSString
        if let data = cache.object(forKey: key) {
            return data as Data
        }
        guard var image = UIImage(named: name) else { return nil }
        if let colorHex {
            image = image.withTintColor(UIColor(hex: colorHex))
        }
        let data = UIGraphicsImageRenderer(size: image.size).pngData { _ in image.draw(at: .zero) }
        cache.setObject(data as NSData, forKey: key)
        return data
    }
}

#endif
