//
//  OpenIntents.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import Foundation

struct OpenItemIntent: OpenIntent {
    static let title: LocalizedStringResource = "app_intents.open_item.title"
    static let description = IntentDescription("app_intents.open_item.description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "app_intents.item.name")
    var target: ZoteroItemEntity

    @Dependency private var session: IntentSession

    func perform() async throws -> some IntentResult {
        let id = target.id
        try await session.show { $0.itemDetail(key: id.key, libraryId: id.libraryId) }
        return .result()
    }
}

struct OpenAttachmentIntent: OpenIntent {
    static let title: LocalizedStringResource = "app_intents.open_attachment.title"
    static let description = IntentDescription("app_intents.open_attachment.description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "app_intents.attachment.name")
    var target: ZoteroAttachmentEntity
    @Parameter(title: "app_intents.open_attachment.page", description: "app_intents.open_attachment.page_description")
    var page: Int?

    @Dependency private var session: IntentSession

    func perform() async throws -> some IntentResult {
        let id = target.id
        let page = page
        try await session.show { $0.attachment(id, page: page) }
        return .result()
    }
}

struct OpenNoteIntent: OpenIntent {
    static let title: LocalizedStringResource = "app_intents.open_note.title"
    static let description = IntentDescription("app_intents.open_note.description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "app_intents.note.name")
    var target: ZoteroNoteEntity

    @Dependency private var session: IntentSession

    func perform() async throws -> some IntentResult {
        let id = target.id
        try await session.show { $0.note(key: id.key, libraryId: id.libraryId) }
        return .result()
    }
}

struct OpenAnnotationIntent: OpenIntent {
    static let title: LocalizedStringResource = "app_intents.open_annotation.title"
    static let description = IntentDescription("app_intents.open_annotation.description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "app_intents.annotation.name")
    var target: ZoteroAnnotationEntity

    @Dependency private var session: IntentSession

    func perform() async throws -> some IntentResult {
        let id = target.id
        let attachmentKey = try await session.read { coordinator in
            return try coordinator.perform(request: ReadItemDbRequest(libraryId: id.libraryId, key: id.key)).parent?.key
        }
        guard let attachmentKey else { throw IntentSession.Error.notFound }
        try await session.show { $0.attachment(LibraryObjectIdentifier(libraryId: id.libraryId, key: attachmentKey), annotation: id.key) }
        return .result()
    }
}

struct OpenCollectionIntent: OpenIntent {
    static let title: LocalizedStringResource = "app_intents.open_collection.title"
    static let description = IntentDescription("app_intents.open_collection.description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "app_intents.collection.name")
    var target: ZoteroCollectionEntity

    @Dependency private var session: IntentSession

    func perform() async throws -> some IntentResult {
        let id = target.id
        try await session.show { $0.collection(id) }
        return .result()
    }
}

struct OpenLibraryIntent: AppIntent {
    static let title: LocalizedStringResource = "app_intents.open_library.title"
    static let description = IntentDescription("app_intents.open_library.description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let openAppWhenRun = true

    @Dependency private var session: IntentSession

    func perform() async throws -> some IntentResult {
        try await session.show { _ in .items(collectionId: .custom(.all), libraryId: .custom(.myLibrary), searchTerm: nil) }
        return .result()
    }
}

struct AddByIdentifierIntent: AppIntent {
    static let title: LocalizedStringResource = "app_intents.add_by_identifier.title"
    static let description = IntentDescription("app_intents.add_by_identifier.description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let openAppWhenRun = true

    @Dependency private var session: IntentSession

    func perform() async throws -> some IntentResult {
        try await session.show { _ in .identifierLookup(libraryId: .custom(.myLibrary)) }
        return .result()
    }
}

extension CustomURLController {
    /// Attachments which can't be opened in a reader are shown in detail of their item.
    func attachment(_ id: LibraryObjectIdentifier, page: Int? = nil, annotation: String? = nil) -> Kind? {
        let pageIndex = page.flatMap({ $0 > 0 ? $0 - 1 : nil })
        return itemReader(key: id.key, libraryId: id.libraryId, page: pageIndex, annotation: annotation) ?? itemDetail(key: id.key, libraryId: id.libraryId)
    }

    func collection(_ id: LibraryObjectIdentifier) -> Kind? {
        return collection(key: id.key, libraryId: id.libraryId)
    }
}

#endif
