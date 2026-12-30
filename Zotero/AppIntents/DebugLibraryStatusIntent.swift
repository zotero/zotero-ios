//
//  DebugLibraryStatusIntent.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if DEBUG && (FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL)

import AppIntents

/// Verifies that the user session is available to intents when the app is launched in background.
struct DebugLibraryStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Debug Library Status"

    @Dependency private var session: IntentSession

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let count = try await session.read { coordinator in
            return try coordinator.perform(request: ReadItemsDbRequest(collectionId: .custom(.all), libraryId: .custom(.myLibrary))).count
        }
        return .result(value: count, dialog: "My Library contains \(count) items.")
    }
}

struct DebugAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: DebugLibraryStatusIntent(),
            phrases: ["Debug library status in \(.applicationName)"],
            shortTitle: "Debug Library Status",
            systemImageName: "ladybug"
        )
    }
}

#endif
