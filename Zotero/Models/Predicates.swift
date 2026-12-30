//
//  Predicates.swift
//  Zotero
//
//  Created by Michal Rentka on 27/03/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

extension NSPredicate {
    static func key(_ key: String) -> NSPredicate {
        return NSPredicate(format: "key = %@", key)
    }

    static func key(in keys: [String]) -> NSPredicate {
        return NSPredicate(format: "key in %@", keys)
    }

    static func key(in keys: Set<String>) -> NSPredicate {
        return NSPredicate(format: "key in %@", keys)
    }

    static func key(notIn keys: [String]) -> NSPredicate {
        return NSPredicate(format: "not key in %@", keys)
    }

    static func key(notIn keys: Set<String>) -> NSPredicate {
        return NSPredicate(format: "not key in %@", keys)
    }

    static func key(_ key: String, in libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.key(key), .library(with: libraryId)])
    }

    static func attachmentKey(_ key: String) -> NSPredicate {
        return NSPredicate(format: "attachmentKey = %@", key)
    }

    static func attachmentKey(_ key: String, in libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.attachmentKey(key), .library(with: libraryId)])
    }

    static func keys(_ keys: [String], in libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.key(in: keys),
                                                                   .library(with: libraryId)])
    }

    static func keys(_ keys: Set<String>, in libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.key(in: keys),
                                                                   .library(with: libraryId)])
    }

    static func key(notIn keys: [String], in libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.library(with: libraryId), .key(notIn: keys)])
    }

    static func key(_ key: String, andBaseKey baseKey: String) -> NSPredicate {
        return NSPredicate(format: "key = %@ AND baseKey = %@", key, baseKey)
    }

    static func baseKey(_ baseKey: String) -> NSPredicate {
        return NSPredicate(format: "baseKey = %@", baseKey)
    }

    static func tagName(_ name: String) -> NSPredicate {
        return NSPredicate(format: "tag.name = %@", name)
    }

    static func tagName(in names: [String]) -> NSPredicate {
        return NSPredicate(format: "tag.name in %@", names)
    }

    static func tagName(in names: Set<String>) -> NSPredicate {
        return NSPredicate(format: "tag.name in %@", names)
    }

    static func tagName(notIn names: [String]) -> NSPredicate {
        return NSPredicate(format: "not tag.name in %@", names)
    }

    static func name(_ name: String) -> NSPredicate {
        return NSPredicate(format: "name = %@", name)
    }

    static func name(in names: [String]) -> NSPredicate {
        return NSPredicate(format: "name in %@", names)
    }

    static func name(in names: Set<String>) -> NSPredicate {
        return NSPredicate(format: "name in %@", names)
    }

    static func name(notIn names: [String]) -> NSPredicate {
        return NSPredicate(format: "not name in %@", names)
    }

    static func name(notIn names: Set<String>) -> NSPredicate {
        return NSPredicate(format: "not name in %@", names)
    }

    static func name(_ name: String, in libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.name(name),
                                                                   .library(with: libraryId)])
    }

    static func names(_ names: [String], in libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.name(in: names),
                                                                   .library(with: libraryId)])
    }

    static func names(_ names: Set<String>, in libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.name(in: names),
                                                                   .library(with: libraryId)])
    }

    static func library(with identifier: LibraryIdentifier) -> NSPredicate {
        switch identifier {
        case .custom(let type):
            return NSPredicate(format: "customLibraryKey = %d", type.rawValue)

        case .group(let identifier):
            return NSPredicate(format: "groupKey = %d", identifier)
        }
    }

    static func parentLibrary(with identifier: LibraryIdentifier) -> NSPredicate {
        switch identifier {
        case .custom(let type):
            return NSPredicate(format: "parent.customLibraryKey = %d", type.rawValue)

        case .group(let identifier):
            return NSPredicate(format: "parent.groupKey = %d", identifier)
        }
    }

    static func typedTagLibrary(with identifier: LibraryIdentifier) -> NSPredicate {
        switch identifier {
        case .custom(let type):
            return NSPredicate(format: "tag.customLibraryKey = %d", type.rawValue)

        case .group(let identifier):
            return NSPredicate(format: "tag.groupKey = %d", identifier)
        }
    }

    static var changed: NSPredicate {
        return NSPredicate(format: "changes.@count > 0")
    }

    static var notChanged: NSPredicate {
        return NSPredicate(format: "changes.@count = 0")
    }

    static var changesNotPaused: NSPredicate {
        return NSPredicate(format: "changesSyncPaused == false")
    }

    static var attachmentChanged: NSPredicate {
        return NSPredicate(format: "attachmentNeedsSync = true")
    }

    static var changedByUser: NSPredicate {
        return NSPredicate(format: "changeType = %d", UpdatableChangeType.user.rawValue)
    }

    static var userChanges: NSPredicate {
        let changed = NSCompoundPredicate(orPredicateWithSubpredicates: [.changed, .deleted(true)])
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.changedByUser, changed])
    }

    static var itemUserChanges: NSPredicate {
        let changed = NSCompoundPredicate(orPredicateWithSubpredicates: [.changed, .attachmentChanged, .deleted(true)])
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.changedByUser, changed, .changesNotPaused])
    }

    static var settingsChanges: NSPredicate {
        let changes = NSCompoundPredicate(orPredicateWithSubpredicates: [.changed, .deleted(true)])
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.changedByUser, changes])
    }

    static var changesWithoutDeletions: NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.changed, .deleted(false)])
    }

    static func changesWithoutDeletions(in libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.changed,
                                                                   .library(with: libraryId),
                                                                   .deleted(false)])
    }

    static func itemChangesWithoutDeletions(in libraryId: LibraryIdentifier) -> NSPredicate {
        let changePredicate = NSCompoundPredicate(orPredicateWithSubpredicates: [.changed, .attachmentChanged])
        return NSCompoundPredicate(andPredicateWithSubpredicates: [changePredicate,
                                                                   .library(with: libraryId),
                                                                   .deleted(false)])
    }

    static func changesOrDeletions(in libraryId: LibraryIdentifier) -> NSPredicate {
        let changesPredicate = NSCompoundPredicate(orPredicateWithSubpredicates: [.changed, .deleted(true)])
        return NSCompoundPredicate(andPredicateWithSubpredicates: [changesPredicate,
                                                                   .library(with: libraryId)])
    }

    static func syncState(_ syncState: ObjectSyncState) -> NSPredicate {
        return NSPredicate(format: "syncState = %d", syncState.rawValue)
    }

    static func notSyncState(_ syncState: ObjectSyncState) -> NSPredicate {
        return NSPredicate(format: "syncState != %d", syncState.rawValue)
    }

    static func notSyncState(_ syncState: ObjectSyncState, in libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.notSyncState(syncState),
                                                                   .library(with: libraryId)])
    }

    static func deleted(_ deleted: Bool) -> NSPredicate {
        return NSPredicate(format: "deleted = %@", NSNumber(value: deleted))
    }

    static func deleted(_ deleted: Bool, in libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [.library(with: libraryId),
                                                                   .deleted(deleted)])
    }

    static func isTrash(_ trash: Bool) -> NSPredicate {
        return NSPredicate(format: "trash = %@", NSNumber(booleanLiteral: trash))
    }

    static func trashedCollections(in libraryId: LibraryIdentifier) -> NSPredicate {
        let predicates: [NSPredicate] = [.library(with: libraryId), .deleted(false), .isTrash(true), .notSyncState(.dirty)]
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }
    
    static var notTrashedOrDeleted: NSPredicate {
        let predicates: [NSPredicate] = [.deleted(false), .isTrash(false), .notSyncState(.dirty)]
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    private static func baseItemPredicates(isTrash: Bool, libraryId: LibraryIdentifier) -> [NSPredicate] {
        var predicates: [NSPredicate] = [.library(with: libraryId), .notSyncState(.dirty), .deleted(false), .isTrash(isTrash)]
        if !isTrash {
            predicates.append(NSPredicate(format: "parent = nil"))
        }
        return predicates
    }

    static func items(for libraryId: LibraryIdentifier) -> NSPredicate {
        var predicates: [NSPredicate] = [.library(with: libraryId), .notSyncState(.dirty), .deleted(false)]
        predicates.append(NSPredicate(format: "parent = nil"))
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    static func items(for collectionId: CollectionIdentifier, libraryId: LibraryIdentifier) -> NSPredicate {
        var predicates = self.baseItemPredicates(isTrash: collectionId.isTrash, libraryId: libraryId)

        switch collectionId {
        case .collection(let key):
            predicates.append(NSPredicate(format: "any collections.key = %@", key))

        case .custom(let type):
            switch type {
            case .unfiled:
                predicates.append(NSPredicate(format: "collections.@count == 0"))

            case .recentlyRead:
                let lastDate = Calendar.current.date(byAdding: .day, value: -14, to: Date())!
                predicates.append(NSPredicate(format: "lastRead >= %@ or any children.lastRead >= %@", lastDate as NSDate, lastDate as NSDate))

            case .publications:
                predicates.append(NSPredicate(format: "inPublications = true"))

            case .all, .trash:
                break
            }

        case .search: break
        }

        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    static func items(forCollections keys: Set<String>, libraryId: LibraryIdentifier) -> NSPredicate {
        var predicates = self.baseItemPredicates(isTrash: false, libraryId: libraryId)
        predicates.append(NSPredicate(format: "any collections.key in %@", keys))
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    static func items(type: String, notSyncState syncState: ObjectSyncState, trash: Bool? = nil) -> NSPredicate {
        var predicates: [NSPredicate] = [.item(type: type), .notSyncState(syncState)]
        if let trash = trash {
            predicates.append(.isTrash(trash))
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    private static func baseAllAttachmentsPredicates(for libraryId: LibraryIdentifier) -> [NSPredicate] {
        return [.library(with: libraryId), .notSyncState(.dirty), .deleted(false), .isTrash(false), .item(type: ItemTypes.attachment)]
    }

    static func allAttachments(for collectionId: CollectionIdentifier, libraryId: LibraryIdentifier) -> NSPredicate {
        var predicates: [NSPredicate] = self.baseAllAttachmentsPredicates(for: libraryId)

        switch collectionId {
        case .collection(let key):
            let selfInCollection = NSPredicate(format: "any collections.key = %@", key)
            let parentInCollection = NSPredicate(format: "any parent.collections.key = %@", key)
            predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: [selfInCollection, parentInCollection]))

        case .custom(let type):
            switch type {
            case .publications:
                let selfInPublications = NSPredicate(format: "inPublications = true")
                let parentInPublications = NSPredicate(format: "parent.inPublications = true")
                predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: [selfInPublications, parentInPublications]))

            case .all, .trash, .unfiled, .recentlyRead:
                break
            }

        case .search:
            break
        }

        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    static func allAttachments(forCollections keys: Set<String>, libraryId: LibraryIdentifier) -> NSPredicate {
        var predicates: [NSPredicate] = self.baseAllAttachmentsPredicates(for: libraryId)

        let selfInCollections = NSPredicate(format: "any collections.key in %@", keys)
        let parentInCollections = NSPredicate(format: "any parent.collections.key in %@", keys)
        predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: [selfInCollections, parentInCollections]))

        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    static var attachmentNeedsUpload: NSPredicate {
        return NSPredicate(format: "attachmentNeedsSync = true")
    }

    static func item(type: String) -> NSPredicate {
        return NSPredicate(format: "rawType = %@", type)
    }

    static func item(notTypeIn itemTypes: Set<String>) -> NSPredicate {
        return NSPredicate(format: "not rawType in %@", itemTypes)
    }

    static func itemsNotChangedAndNeedUpload(in libraryId: LibraryIdentifier) -> NSPredicate {
        let parentNotDeleted = NSPredicate(format: "parent = nil or parent.deleted = false")
        return NSCompoundPredicate(andPredicateWithSubpredicates: [
            .notChanged,
            .attachmentNeedsUpload,
            .item(type: ItemTypes.attachment),
            .library(with: libraryId),
            .deleted(false),
            parentNotDeleted
        ])
    }

    static var itemHasDownloadedFile: NSPredicate {
        return NSPredicate(format: "fileDownloaded = true or any children.fileDownloaded = true")
    }

    static func itemTitle(contains text: String) -> NSPredicate {
        return NSPredicate(format: "sortTitle contains[c] %@", RItem.sortTitle(from: text))
    }

    static func itemTitle(equalTo text: String) -> NSPredicate {
        return NSPredicate(format: "sortTitle ==[c] %@", RItem.sortTitle(from: text))
    }

    /// Matches items with a creator whose name contains all words of given name.
    static func itemCreator(matching name: String) -> NSPredicate {
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return NSPredicate(value: false) }
        let format = words.map({ _ in "($creator.name contains[cd] %@ or $creator.firstName contains[cd] %@ or $creator.lastName contains[cd] %@)" }).joined(separator: " and ")
        return NSPredicate(format: "SUBQUERY(creators, $creator, \(format)).@count > 0", argumentArray: words.flatMap({ [$0, $0, $0] }))
    }

    static func itemYear(_ year: Int?) -> NSPredicate {
        guard let year else { return NSPredicate(format: "hasParsedYear = false") }
        return NSPredicate(format: "parsedYear = %d", year)
    }

    static func itemYear(from: Int?, to: Int?) -> NSPredicate {
        var predicates = [NSPredicate(format: "hasParsedYear = true")]
        if let from {
            predicates.append(NSPredicate(format: "parsedYear >= %d", from))
        }
        if let to {
            predicates.append(NSPredicate(format: "parsedYear <= %d", to))
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    /// Matches tags of the item, its children and their children.
    static func itemTag(named name: String) -> NSPredicate {
        return NSPredicate(
            format: "any tags.tag.name == %@ or any children.tags.tag.name == %@ or SUBQUERY(children, $item, any $item.children.tags.tag.name == %@).@count > 0",
            name, name, name
        )
    }

    static func itemField(_ key: String, in values: [String]) -> NSPredicate {
        return NSPredicate(format: "SUBQUERY(fields, $field, $field.key = %@ and $field.value in %@).@count > 0", key, values)
    }

    static func itemField(_ key: String, equalTo value: String) -> NSPredicate {
        return NSPredicate(format: "SUBQUERY(fields, $field, $field.key = %@ and $field.value ==[c] %@).@count > 0", key, value)
    }

    static func itemField(_ key: String, contains text: String) -> NSPredicate {
        return NSPredicate(format: "SUBQUERY(fields, $field, $field.key = %@ and $field.value contains[c] %@).@count > 0", key, text)
    }

    static func item(descendantOf key: String) -> NSPredicate {
        return NSPredicate(format: "parent.key = %@ or parent.parent.key = %@", key, key)
    }

    /// Trashing an item doesn't change its children, so parents need to be checked as well.
    static func availableItems(type: String, libraryId: LibraryIdentifier) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: [
            .library(with: libraryId),
            .item(type: type),
            .notTrashedOrDeleted,
            NSPredicate(format: "parent = nil or (parent.trash = false and parent.deleted = false)"),
            NSPredicate(format: "parent = nil or parent.parent = nil or (parent.parent.trash = false and parent.parent.deleted = false)"),
            NSCompoundPredicate(notPredicateWithSubpredicate: .itemField(FieldKeys.Item.Attachment.linkMode, in: [LinkMode.embeddedImage.rawValue]))
        ])
    }

    /// Matches attachments, notes and annotations whose own text or title of a parent contain all components.
    static func childItemSearch(for components: [String]) -> NSPredicate {
        let predicates = components.map({ text in
            return NSCompoundPredicate(orPredicateWithSubpredicates: [
                NSPredicate(format: "sortTitle contains[c] %@", text),
                NSPredicate(format: "parent.sortTitle contains[c] %@", text),
                NSPredicate(format: "parent.parent.sortTitle contains[c] %@", text),
                NSPredicate(format: "htmlFreeContent contains[c] %@", text),
                .itemField(FieldKeys.Item.Annotation.text, contains: text)
            ])
        })
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    static func itemSearch(for components: [String]) -> NSPredicate {
        let predicates = components.map({ self.itemSearchSubpredicates(for: $0) })
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    private static func itemSearchSubpredicates(for text: String) -> NSPredicate {
        let keyPredicate = NSPredicate(format: "key == %@", text)
        let childrenKeyPredicate = NSPredicate(format: "any children.key == %@", text)
        // TODO: - ideally change back to "==" if Realm issue is fixed
        let childrenChildrenKeyPredicate = NSPredicate(format: "any children.children.key contains %@", text)
        let contentPredicate = NSPredicate(format: "htmlFreeContent contains[c] %@", text)
        let childrenContentPredicate = NSPredicate(format: "any children.htmlFreeContent contains[c] %@", text)
        let childrenChildrenContentPredicate = NSPredicate(format: "any children.children.htmlFreeContent contains[c] %@", text)
        let titlePredicate = NSPredicate(format: "sortTitle contains[c] %@", text)
        let childrenTitlePredicate = NSPredicate(format: "any children.sortTitle contains[c] %@", text)
        let creatorFullNamePredicate = NSPredicate(format: "any creators.name contains[c] %@", text)
        let creatorFirstNamePredicate = NSPredicate(format: "any creators.firstName contains[c] %@", text)
        let creatorLastNamePredicate = NSPredicate(format: "any creators.lastName contains[c] %@", text)
        let tagPredicate = NSPredicate(format: "any tags.tag.name contains[c] %@", text)
        let childrenTagPredicate = NSPredicate(format: "any children.tags.tag.name contains[c] %@", text)
        let childrenChildrenTagPredicate = NSPredicate(format: "any children.children.tags.tag.name contains[c] %@", text)
        let fieldsPredicate = NSPredicate(format: "any fields.value contains[c] %@", text)
        let childrenFieldsPredicate = NSPredicate(format: "any children.fields.value contains[c] %@", text)
        let childrenChildrenFieldsPredicate = NSPredicate(format: "any children.children.fields.value contains[c] %@", text)

        var predicates = [
            keyPredicate,
            titlePredicate,
            contentPredicate,
            creatorFullNamePredicate,
            creatorFirstNamePredicate,
            creatorLastNamePredicate,
            tagPredicate,
            childrenKeyPredicate,
            childrenTitlePredicate,
            childrenContentPredicate,
            childrenTagPredicate,
            childrenChildrenKeyPredicate,
            childrenChildrenContentPredicate,
            childrenChildrenTagPredicate,
            fieldsPredicate,
            childrenFieldsPredicate,
            childrenChildrenFieldsPredicate
        ]

        if let int = Int(text) {
            let yearPredicate = NSPredicate(format: "parsedYear == %d", int)
            predicates.insert(yearPredicate, at: 3)
        }

        return NSCompoundPredicate(orPredicateWithSubpredicates: predicates)
    }

    static func linkType(_ type: LinkType) -> NSPredicate {
        return NSPredicate(format: "type = %@", type.rawValue)
    }

    static func parent(_ parentKey: String, in libraryId: LibraryIdentifier) -> NSPredicate {
        let libraryPredicate: NSPredicate = .parentLibrary(with: libraryId)
        let parentPredicate: NSPredicate = NSPredicate(format: "parent.key = %@", parentKey)
        return NSCompoundPredicate(andPredicateWithSubpredicates: [libraryPredicate, parentPredicate])
    }

    static func parentKey(_ parentKey: String, in library: LibraryIdentifier) -> NSPredicate {
        let libraryPredicate: NSPredicate = .library(with: library)
        let parentPredicate: NSPredicate = .parentKey(parentKey)
        return NSCompoundPredicate(andPredicateWithSubpredicates: [libraryPredicate, parentPredicate])
    }

    static func parentKey(_ parentKey: String) -> NSPredicate {
        return NSPredicate(format: "parentKey = %@", parentKey)
    }

    static var parentKeyNil: NSPredicate {
        return NSPredicate(format: "parentKey == nil")
    }

    static func groupId(_ identifier: Int) -> NSPredicate {
        return NSPredicate(format: "identifier == %d", identifier)
    }

    static func file(downloaded: Bool) -> NSPredicate {
        return NSPredicate(format: "fileDownloaded = %@", NSNumber(booleanLiteral: downloaded))
    }

    static var baseTagsToDelete: NSPredicate {
        let count = NSPredicate(format: "tag.tags.@count == 1")
        let special = NSPredicate(format: "tag.color == %@ or tag.emojiGroup == nil", "")
        return NSCompoundPredicate(andPredicateWithSubpredicates: [special, count])
    }
}
