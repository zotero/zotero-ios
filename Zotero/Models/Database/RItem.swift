//
//  RItem.swift
//  Zotero
//
//  Created by Michal Rentka on 07/02/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift
import RealmSwift

struct RItemChanges: OptionSet {
    typealias RawValue = Int16

    let rawValue: Int16

    init(rawValue: Int16) {
        self.rawValue = rawValue
    }
}

extension RItemChanges {
    static let type = RItemChanges(rawValue: 1 << 0)
    static let trash = RItemChanges(rawValue: 1 << 1)
    static let parent = RItemChanges(rawValue: 1 << 2)
    static let collections = RItemChanges(rawValue: 1 << 3)
    static let fields = RItemChanges(rawValue: 1 << 4)
    static let tags = RItemChanges(rawValue: 1 << 5)
    static let creators = RItemChanges(rawValue: 1 << 6)
    static let relations = RItemChanges(rawValue: 1 << 7)
    /// Rect geometry of an annotation changed - both `RItem.rects` and `RItem.nextPageRects`, since they are submitted together as
    /// part of `annotationPosition`.
    static let rects = RItemChanges(rawValue: 1 << 8)
    static let paths = RItemChanges(rawValue: 1 << 9)
    static let lastRead = RItemChanges(rawValue: 1 << 10)
}

final class RItem: Object {
    static let observableKeypathsForItemList: [String] = [
        "rawType",
        "baseTitle",
        "displayTitle",
        "sortTitle",
        "creatorSummary",
        "sortCreatorSummary",
        "hasCreatorSummary",
        "parsedDate",
        "hasParsedDate",
        "parsedYear",
        "hasParsedYear",
        "publisher",
        "hasPublisher",
        "publicationTitle",
        "hasPublicationTitle",
        "children.backendMd5",
        // Local changes of attachments which decide the main attachment (synced changes rewrite `backendMd5` above).
        "children.trash",
        "children.deleted",
        "children.syncState",
        "tags"
    ]
    static let observableKeypathsForItemDetail: [String] = ["version", "changeType", "children.version"]
    /// Properties which make up an annotation in the readers. Observing only these keeps writes to the parent attachment (e.g. its last read date or
    /// sync state) from reporting every annotation as modified.
    static let observableKeypathsForAnnotations: [String] = [
        "key",
        "rawType",
        "annotationType",
        "annotationSortIndex",
        "deleted",
        "syncState",
        "dateAdded",
        "dateModified",
        "createdBy",
        "createdBy.identifier",
        "createdBy.name",
        "createdBy.username",
        "fields",
        "fields.key",
        "fields.value",
        "tags",
        "tags.type",
        "tags.tag",
        "tags.tag.name",
        "tags.tag.color",
        "tags.tag.emojiGroup",
        "rects",
        "rects.minX",
        "rects.minY",
        "rects.maxX",
        "rects.maxY",
        "nextPageRects",
        "nextPageRects.minX",
        "nextPageRects.minY",
        "nextPageRects.maxX",
        "nextPageRects.maxY",
        "paths",
        "paths.sortIndex",
        "paths.coordinates",
        "paths.coordinates.value",
        "paths.coordinates.sortIndex"
    ]

    @Persisted(indexed: true) var key: String
    @Persisted var rawType: String
    @Persisted var baseTitle: String
    @Persisted var inPublications: Bool
    @Persisted var dateAdded: Date
    @Persisted var dateModified: Date
    @Persisted var parent: RItem?
    @Persisted var createdBy: RUser?
    @Persisted var lastModifiedBy: RUser?
    @Persisted var customLibraryKey: RCustomLibraryType?
    @Persisted var groupKey: Int?
    @Persisted(originProperty: "items") var collections: LinkingObjects<RCollection>
    @Persisted var fields: List<RItemField>
    @Persisted(originProperty: "parent") var children: LinkingObjects<RItem>
    @Persisted(originProperty: "item") var tags: LinkingObjects<RTypedTag>
    @Persisted var creators: List<RCreator>
    @Persisted var links: List<RLink>
    @Persisted var relations: List<RRelation>
    /// Indicates which local changes need to be synced to backend
    @Persisted var changes: List<RObjectChange>
    /// Indicates whether `SyncController` should try to sync `changes`
    @Persisted var changesSyncPaused: Bool
    /// Date indicating when this item was moved to trash
    @Persisted var trashDate: Date?
    /// For attachment items only, indicates when attachment has been read / opened
    @Persisted(indexed: true) var lastRead: Date?

    // MARK: - Attachment data
    @Persisted var backendMd5: String
    @Persisted var fileDownloaded: Bool
    @Persisted var fileCompressed: Bool
    // MARK: - Annotation data
    @Persisted var rects: List<RRect>
    /// Rects on the page following the annotation's `pageIndex`. Non-empty only for highlights and underlines which span a page
    /// break, in which case `rects` contain the part on the first page.
    @Persisted var nextPageRects: List<RRect>
    @Persisted var paths: List<RPath>
    // MARK: - Derived data
    /// Localized type based on current localization of device, used for sorting
    @Persisted var localizedType: String
    /// Title which is displayed in items list
    @Persisted var displayTitle: String
    /// Title by which the item list is sorted
    @Persisted var sortTitle: String
    /// Summary of creators collected from linked RCreators
    @Persisted var creatorSummary: String?
    /// Summary of creators used for sorting
    @Persisted var sortCreatorSummary: String?
    /// Indicates whether this instance has nonempty creatorSummary, helper variable, used in sorting so that we can show items with summaries
    /// first and sort them in any order we want (asd/desc) and all other items later
    @Persisted var hasCreatorSummary: Bool
    /// Date that was parsed from "date" field
    @Persisted var parsedDate: Date?
    /// Indicates whether this instance has nonempty parsedDate, helper variable, used in sorting so that we can show items with dates
    /// first and sort them in any order we want (asd/desc) and all other items later
    @Persisted var hasParsedDate: Bool
    /// Year that was parsed from "date" field
    @Persisted var parsedYear: Int
    /// Indicates whether this instance has nonempty parsedYear, helper variable, used in sorting so that we can show items with years
    /// first and sort them in any order we want (asd/desc) and all other items later
    @Persisted var hasParsedYear: Bool
    /// Value taken from publisher field
    @Persisted var publisher: String?
    /// Indicates whether this instance has nonempty publisher, helper variable, used in sorting so that we can show items with publishers
    /// first and sort them in any order we want (asd/desc) and all other items later
    @Persisted var hasPublisher: Bool
    /// Value taken from publicationTitle field
    @Persisted var publicationTitle: String?
    /// Indicates whether this instance has nonempty publicationTitle, helper variable, used in sorting so that we can show items with titles
    /// first and sort them in any order we want (asd/desc) and all other items later
    @Persisted var hasPublicationTitle: Bool
    /// Most recent lastRead date considering both the item's own lastRead and all children's lastRead dates. Used for sorting in recently read collection.
    @Persisted var effectiveLastRead: Date?
    /// Type of annotation
    @Persisted var annotationType: String
    /// Sort index for annotations
    @Persisted(indexed: true) var annotationSortIndex: String
    // MARK: - Sync data
    /// Indicates whether the object is trashed locally and needs to be synced with backend
    @Persisted var trash: Bool
    /// Indicates local version of object
    @Persisted(indexed: true) var version: Int
    /// Indicates whether attachemnt (file) needs to be uploaded to backend
    @Persisted var attachmentNeedsSync: Bool
    /// State which indicates whether object is synced with backend data, see ObjectSyncState for more info
    @Persisted var syncState: ObjectSyncState
    /// Date when last sync attempt was performed on this object
    @Persisted var lastSyncDate: Date
    /// Number of retries for sync of this object
    @Persisted var syncRetries: Int
    /// Raw value for `UpdatableChangeType`, indicates whether current update of item has been made by user or sync process.
    @Persisted var changeType: UpdatableChangeType
    /// Indicates whether the object is deleted locally and needs to be synced with backend
    @Persisted var deleted: Bool
    /// Comment (for annotations) or note (for notes) text without HTML tags
    @Persisted var htmlFreeContent: String?
    /// Selected override speech language for this item
    @Persisted var speechLanguage: String?
    /// Last reader scale selected for this item. This value is local only.
    @Persisted var readerScale: Double?

    var doi: String? {
        return self.fields.filter(.key(FieldKeys.Item.doi)).first.flatMap({ field -> String? in
            let doi = FieldKeys.Item.clean(doi: field.value)
            return !doi.isEmpty ? doi : nil
        })
    }

    var urlString: String? {
        return self.fields.filter(.key(FieldKeys.Item.url)).first?.value
    }

    // MARK: - Sync properties

    var changedFields: RItemChanges {
        var changes: RItemChanges = []
        for change in self.changes {
            changes.insert(RItemChanges(rawValue: change.rawChanges))
        }
        return changes
    }

    // MARK: - Helpers

    func set(title: String) {
        self.baseTitle = title
        self.updateDerivedTitles()
    }

    func set(publicationTitle: String?) {
        self.publicationTitle = publicationTitle?.lowercased()
        self.hasPublicationTitle = publicationTitle?.isEmpty == false
    }

    func set(publisher: String?) {
        self.publisher = publisher?.lowercased()
        self.hasPublisher = publisher?.isEmpty == false
    }

    /// Sets the annotation sort index, kept both in its field and in `annotationSortIndex`.
    /// - returns: `true` if the field changed.
    func set(annotationSortIndex sortIndex: String) -> Bool {
        guard let field = fields.filter(.key(FieldKeys.Item.Annotation.sortIndex)).first, field.value != sortIndex else { return false }
        field.value = sortIndex
        field.changed = true
        annotationSortIndex = sortIndex
        return true
    }

    func updateDerivedTitles() {
        let displayTitle = ItemTitleFormatter.displayTitle(for: self)
        if self.displayTitle != displayTitle {
            self.displayTitle = displayTitle
        }
        self.updateSortTitle()
    }

    static func sortTitle(from title: String) -> String {
        return title.strippedRichTextTags.folding(options: .diacriticInsensitive, locale: .current).trimmingCharacters(in: CharacterSet(charactersIn: "[]'\"")).lowercased()
    }

    private func updateSortTitle() {
        let newTitle = RItem.sortTitle(from: displayTitle)
        if newTitle != sortTitle {
            sortTitle = newTitle
        }
    }

    func setDateFieldMetadata(_ date: String, parser: DateParser) {
        let components = parser.parse(string: date)
        self.parsedYear = components?.year ?? 0
        self.hasParsedYear = self.parsedYear != 0
        self.parsedDate = components?.date
        self.hasParsedDate = self.parsedDate != nil
    }

    func clearDateFieldMedatada() {
        self.parsedYear = 0
        self.hasParsedYear = false
        self.parsedDate = nil
        self.hasParsedDate = false
    }

    func updateEffectiveLastRead() {
        switch rawType {
        case ItemTypes.annotation:
            return

        case ItemTypes.attachment:
            effectiveLastRead = lastRead

        default:
            let childrenMaxLastRead = children.compactMap(\.lastRead).max()
            let dates = [lastRead, childrenMaxLastRead].compactMap({ $0 })
            effectiveLastRead = dates.max()
        }
        parent?.updateEffectiveLastRead()
    }

    func updateCreatorSummary() {
        self.creatorSummary = CreatorSummaryFormatter.summary(for: self.creators)
        self.sortCreatorSummary = self.creatorSummary?.lowercased()
        self.hasCreatorSummary = self.creatorSummary != nil
    }

    /// Value of a field which the item is expected to have. A missing field is logged.
    func fieldValue(for key: String) -> String? {
        let value = fields.filter(.key(key)).first?.value
        if value == nil {
            DDLogError("RItem: \(rawType) \(self.key) missing value for `\(key)`")
        }
        return value
    }
}

final class RItemField: EmbeddedObject {
    @Persisted var key: String
    @Persisted var baseKey: String?
    @Persisted var value: String
    @Persisted var changed: Bool
}
