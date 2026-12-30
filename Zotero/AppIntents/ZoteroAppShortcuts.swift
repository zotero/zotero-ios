//
//  ZoteroAppShortcuts.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents

@available(iOS 17.2, *)
struct ZoteroAppShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .red

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SearchLibraryIntent(),
            phrases: [
                "Search \(.applicationName)",
                "Search my library in \(.applicationName)",
                "Find a paper in \(.applicationName)"
            ],
            shortTitle: "app_intents.search.title",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: OpenCollectionIntent(),
            phrases: [
                "Open a collection in \(.applicationName)",
                "Open \(\.$target) in \(.applicationName)",
                "Open collection \(\.$target) in \(.applicationName)"
            ],
            shortTitle: "app_intents.open_collection.title",
            systemImageName: "folder"
        )
        AppShortcut(
            intent: AddByIdentifierIntent(),
            phrases: [
                "Add by identifier in \(.applicationName)",
                "Add an item to \(.applicationName)",
                "Add a paper to \(.applicationName)"
            ],
            shortTitle: "app_intents.add_by_identifier.title",
            systemImageName: "plus"
        )
        AppShortcut(
            intent: OpenLibraryIntent(),
            phrases: [
                "Open my library in \(.applicationName)",
                "Show all items in \(.applicationName)"
            ],
            shortTitle: "app_intents.open_library.title",
            systemImageName: "books.vertical"
        )
    }
}

#endif
