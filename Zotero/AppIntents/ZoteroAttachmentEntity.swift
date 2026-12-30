//
//  ZoteroAttachmentEntity.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

enum ZoteroAttachmentType: String, AppEnum {
    case pdf
    case epub
    case snapshot
    case image
    case link
    case other

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "app_intents.attachment_type.name"
    static let caseDisplayRepresentations: [ZoteroAttachmentType: DisplayRepresentation] = [
        .pdf: "app_intents.attachment_type.pdf",
        .epub: "app_intents.attachment_type.epub",
        .snapshot: "app_intents.attachment_type.snapshot",
        .image: "app_intents.attachment_type.image",
        .link: "app_intents.attachment_type.link",
        .other: "app_intents.attachment_type.other"
    ]

    init(linkMode: LinkMode?, contentType: String?) {
        if linkMode == .linkedUrl {
            self = .link
            return
        }
        self = Self.allCases.first(where: { type in contentType.flatMap({ type.contentTypes.contains($0) }) ?? false }) ?? .other
    }

    private var contentTypes: [String] {
        switch self {
        case .pdf:
            return ["application/pdf"]

        case .epub:
            return ["application/epub+zip"]

        case .snapshot:
            return ["text/html"]

        case .image:
            return ["image/png", "image/jpeg", "image/gif"]

        case .link, .other:
            return []
        }
    }

    var predicate: NSPredicate {
        let isLink = NSPredicate.itemField(FieldKeys.Item.Attachment.linkMode, in: [LinkMode.linkedUrl.rawValue])
        switch self {
        case .link:
            return isLink

        case .other:
            let known = Self.allCases.flatMap(\.contentTypes)
            return NSCompoundPredicate(notPredicateWithSubpredicate: NSCompoundPredicate(orPredicateWithSubpredicates: [
                isLink,
                .itemField(FieldKeys.Item.Attachment.contentType, in: known)
            ]))

        case .pdf, .epub, .snapshot, .image:
            return NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSCompoundPredicate(notPredicateWithSubpredicate: isLink),
                .itemField(FieldKeys.Item.Attachment.contentType, in: contentTypes)
            ])
        }
    }

    var iconName: String {
        switch self {
        case .pdf:
            return Asset.Images.ItemTypes.pdf.name

        case .epub:
            return Asset.Images.ItemTypes.epub.name

        case .snapshot:
            return Asset.Images.ItemTypes.webPageSnapshot.name

        case .image:
            return Asset.Images.Attachments.detailImage.name

        case .link:
            return Asset.Images.ItemTypes.webPageLinked.name

        case .other:
            return Asset.Images.ItemTypes.document.name
        }
    }
}

/// `FileEntity` is not used, because its identifier is a URL of an existing file. Identifier of an attachment would change each time its file is
/// downloaded or removed.
struct ZoteroAttachmentEntity: AppEntity {
    struct Label: Hashable, Sendable {
        let title: String
        let subtitle: String?
        let type: ZoteroAttachmentType

        init(item: RItem) {
            title = item.displayTitle.isEmpty ? item.localizedType : item.displayTitle
            subtitle = item.parent.map({ ZoteroItemEntity.Label(item: $0).title })
            let linkMode = item.fields.filter(.key(FieldKeys.Item.Attachment.linkMode)).first.flatMap({ LinkMode(rawValue: $0.value) })
            type = ZoteroAttachmentType(linkMode: linkMode, contentType: AttachmentCreator.contentType(for: item))
        }

        var displayRepresentation: DisplayRepresentation {
            return DisplayRepresentation(title: "\(title)", subtitle: subtitle.flatMap({ "\($0)" }), image: .init(named: type.iconName))
        }
    }

    enum Error: Swift.Error {
        case notDownloaded
    }

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "app_intents.attachment.name"
    static let defaultQuery = ZoteroAttachmentQuery()

    let id: LibraryObjectIdentifier
    let label: Label
    fileprivate let file: File?

    @Property(title: "app_intents.item.title")
    var title: String
    @Property(title: "app_intents.attachment.type")
    var type: ZoteroAttachmentType
    @Property(title: "app_intents.attachment.url")
    var url: URL?
    @Property(title: "app_intents.child.item")
    var item: ZoteroItemEntity?
    @Property(title: "app_intents.item.tags")
    var tags: [ZoteroTagEntity]
    @Property(title: "app_intents.item.downloaded")
    var isDownloaded: Bool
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
        file = AttachmentCreator.attachment(for: item, fileStorage: nil, urlDetector: nil)?.file
        title = label.title
        type = label.type
        url = item.urlString.flatMap(URL.init(string:))
        self.item = parents.entity(for: item.parent)
        tags = item.tagEntities
        isDownloaded = item.fileDownloaded
        dateAdded = item.dateAdded
        dateModified = item.dateModified
    }
}

extension ZoteroAttachmentEntity: Transferable {
    private static let exportedTypes: [UTType] = [.pdf, .epub, .html, .png, .jpeg, .gif, .plainText]

    /// App Intents metadata can be extracted only from representations which are listed directly.
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf, exporting: { try $0.sentFile() })
            .exportingCondition({ $0.hasFile(of: .pdf) })
        FileRepresentation(exportedContentType: .epub, exporting: { try $0.sentFile() })
            .exportingCondition({ $0.hasFile(of: .epub) })
        FileRepresentation(exportedContentType: .html, exporting: { try $0.sentFile() })
            .exportingCondition({ $0.hasFile(of: .html) })
        FileRepresentation(exportedContentType: .png, exporting: { try $0.sentFile() })
            .exportingCondition({ $0.hasFile(of: .png) })
        FileRepresentation(exportedContentType: .jpeg, exporting: { try $0.sentFile() })
            .exportingCondition({ $0.hasFile(of: .jpeg) })
        FileRepresentation(exportedContentType: .gif, exporting: { try $0.sentFile() })
            .exportingCondition({ $0.hasFile(of: .gif) })
        FileRepresentation(exportedContentType: .plainText, exporting: { try $0.sentFile() })
            .exportingCondition({ $0.hasFile(of: .plainText) })
        FileRepresentation(exportedContentType: .data, exporting: { try $0.sentFile() })
            .exportingCondition({ entity in entity.file != nil && !exportedTypes.contains(where: { entity.hasFile(of: $0) }) })
    }

    private func hasFile(of type: UTType) -> Bool {
        return file?.mimeType == type.preferredMIMEType
    }

    private func sentFile() throws -> SentTransferredFile {
        guard let url = file?.createUrl(), FileManager.default.fileExists(atPath: url.path) else { throw Error.notDownloaded }
        return SentTransferredFile(url)
    }
}

struct ZoteroAttachmentQuery: EntityQuery {
    @Dependency private var session: IntentSession

    func entities(for identifiers: [LibraryObjectIdentifier]) async throws -> [ZoteroAttachmentEntity] {
        return try await session.read { coordinator in
            return try ZoteroChildItems.entities(type: ItemTypes.attachment, for: identifiers, in: coordinator, transform: ZoteroAttachmentEntity.init)
        }
    }

    func displayRepresentations(for identifiers: [LibraryObjectIdentifier]) async throws -> [LibraryObjectIdentifier: DisplayRepresentation] {
        let labels = try await session.read { coordinator in
            return try ZoteroChildItems.values(type: ItemTypes.attachment, for: identifiers, in: coordinator, transform: ZoteroAttachmentEntity.Label.init)
        }
        return labels.mapValues({ $0.displayRepresentation })
    }

    func suggestedEntities() async throws -> [ZoteroAttachmentEntity] {
        return try await session.read { coordinator in
            let sorting = ZoteroChildItems.Sorting(keyPath: "dateAdded", ascending: false)
            return try Self.entities(sortedBy: [sorting], limit: ZoteroChildItems.suggestionCount, in: coordinator)
        }
    }
}

extension ZoteroAttachmentQuery: EntityStringQuery {
    func entities(matching string: String) async throws -> [ZoteroAttachmentEntity] {
        return try await session.read { coordinator in
            return try Self.entities(predicate: ZoteroChildItems.searchPredicate(for: string), limit: ZoteroChildItems.suggestionCount, in: coordinator)
        }
    }
}

extension ZoteroAttachmentQuery: EntityPropertyQuery {
    static let properties = QueryProperties {
        Property(\ZoteroAttachmentEntity.$title) {
            ContainsComparator { NSPredicate.itemTitle(contains: $0) }
            EqualToComparator { NSPredicate.itemTitle(equalTo: $0) }
        }
        Property(\ZoteroAttachmentEntity.$type) {
            EqualToComparator { $0.predicate }
            NotEqualToComparator { NSCompoundPredicate(notPredicateWithSubpredicate: $0.predicate) }
        }
        Property(\ZoteroAttachmentEntity.$isDownloaded) {
            EqualToComparator { NSPredicate.file(downloaded: $0) }
        }
        Property(\ZoteroAttachmentEntity.$tags) {
            ContainsComparator { NSPredicate.itemTag(named: $0.name) }
        }
        Property(\ZoteroAttachmentEntity.$item) {
            EqualToComparator { $0.map({ NSPredicate.item(descendantOf: $0.id.key) }) ?? NSPredicate(format: "parent = nil") }
        }
        Property(\ZoteroAttachmentEntity.$dateAdded) {
            LessThanComparator { NSPredicate(format: "dateAdded < %@", $0 as NSDate) }
            GreaterThanComparator { NSPredicate(format: "dateAdded > %@", $0 as NSDate) }
            IsBetweenComparator { NSPredicate(format: "dateAdded >= %@ and dateAdded <= %@", $0 as NSDate, $1 as NSDate) }
        }
        Property(\ZoteroAttachmentEntity.$dateModified) {
            LessThanComparator { NSPredicate(format: "dateModified < %@", $0 as NSDate) }
            GreaterThanComparator { NSPredicate(format: "dateModified > %@", $0 as NSDate) }
            IsBetweenComparator { NSPredicate(format: "dateModified >= %@ and dateModified <= %@", $0 as NSDate, $1 as NSDate) }
        }
    }

    static let sortingOptions = SortingOptions {
        SortableBy(\ZoteroAttachmentEntity.$title)
        SortableBy(\ZoteroAttachmentEntity.$dateAdded)
        SortableBy(\ZoteroAttachmentEntity.$dateModified)
    }

    @available(iOS 17.0, *)
    static var findIntentDescription: IntentDescription? {
        return IntentDescription("app_intents.find_attachments.description", resultValueName: "app_intents.find_attachments.result")
    }

    func entities(matching comparators: [NSPredicate], mode: ComparatorMode, sortedBy: [Sort<ZoteroAttachmentEntity>], limit: Int?) async throws -> [ZoteroAttachmentEntity] {
        nonisolated(unsafe) let predicate = ZoteroChildItems.predicate(from: comparators, matchAll: mode == .and)
        let sorting = sortedBy.first.flatMap(Self.sorting).flatMap({ [$0] }) ?? Self.defaultSorting
        return try await session.read { coordinator in
            return try Self.entities(predicate: predicate, sortedBy: sorting, limit: limit, in: coordinator)
        }
    }

    private static func sorting(for sort: Sort<ZoteroAttachmentEntity>) -> ZoteroChildItems.Sorting? {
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

extension ZoteroAttachmentQuery {
    static let defaultSorting = [ZoteroChildItems.Sorting(keyPath: "sortTitle", ascending: true)]

    static func entities(
        predicate: NSPredicate? = nil,
        sortedBy sorting: [ZoteroChildItems.Sorting] = defaultSorting,
        limit: Int? = nil,
        in coordinator: DbCoordinator
    ) throws -> [ZoteroAttachmentEntity] {
        return try ZoteroChildItems.entities(type: ItemTypes.attachment, predicate: predicate, sortedBy: sorting, limit: limit, in: coordinator, transform: ZoteroAttachmentEntity.init)
    }
}

#if compiler(>=6.4)
@available(iOS 27.0, *)
extension ZoteroAttachmentEntity: SyncableEntity {}
#endif

#endif
