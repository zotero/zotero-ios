//
//  SearchLibraryIntent.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import Foundation

@available(iOS 17.2, *)
struct SearchLibraryIntent: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "app_intents.search.title"
    static let description = IntentDescription("app_intents.search.description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let searchScopes: [StringSearchScope] = [.general]

    @Parameter(title: "app_intents.search.term", requestValueDialog: "app_intents.search.term_question")
    var criteria: StringSearchCriteria

    @Dependency private var session: IntentSession

    func perform() async throws -> some IntentResult {
        let term = criteria.term
        // Shortcuts passes an empty text field on without asking for its value.
        guard !term.isEmpty else { throw $criteria.needsValueError("app_intents.search.term_question") }
        try await session.show { $0.search(for: term) }
        return .result()
    }
}

#if compiler(>=6.4)
/// Schema lets Siri find the search by meaning. It's not available before iOS 27, so older versions only have the intent above.
@available(iOS 27.0, *)
@AppIntent(schema: .system.searchInApp)
struct SystemSearchLibraryIntent: ShowInAppSearchResultsIntent {
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let searchScopes: [StringSearchScope] = [.general]

    var criteria: StringSearchCriteria

    @Dependency private var session: IntentSession

    func perform() async throws -> some IntentResult {
        let term = criteria.term
        try await session.show { $0.search(for: term) }
        return .result()
    }
}
#endif

extension CustomURLController {
    func search(for term: String) -> Kind {
        return .items(collectionId: .custom(.all), libraryId: .custom(.myLibrary), searchTerm: term.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

#endif
