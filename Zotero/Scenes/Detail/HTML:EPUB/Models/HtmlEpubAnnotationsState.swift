//
//  HtmlEpubAnnotationsState.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 29/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import OrderedCollections
import RealmSwift

struct HtmlEpubAnnotationsState: ViewModelState {
    struct Changes: OptionSet {
        typealias RawValue = UInt8

        let rawValue: UInt8

        static let annotations = Changes(rawValue: 1 << 0)
        static let selection = Changes(rawValue: 1 << 1)
        static let activeComment = Changes(rawValue: 1 << 2)
        static let sidebarEditing = Changes(rawValue: 1 << 3)
        static let sidebarEditingSelection = Changes(rawValue: 1 << 4)
        static let filter = Changes(rawValue: 1 << 5)
        static let library = Changes(rawValue: 1 << 6)
        static let appearance = Changes(rawValue: 1 << 7)
    }

    let kind: HtmlEpubReaderState.Kind
    let userId: Int
    let username: String

    var library: Library
    var appearance: ReaderSettings.Appearance
    var interfaceStyle: UIUserInterfaceStyle
    /// Keys of annotations listed in the sidebar, filtered by `searchTerm` and `filter`.
    var sortedKeys: OrderedSet<String>
    /// Keys of all annotations listed in the sidebar while a search or filter is active, `nil` otherwise.
    var snapshotKeys: OrderedSet<String>?
    /// `true` if the listed annotations are at least two and have tags or differ in color, so that filtering them makes sense.
    var isFilterAvailable: Bool
    var updatedAnnotationKeys: [String]?
    var selectedAnnotationKey: String?
    var selectionFromSidebar: Bool
    var selectedAnnotationCommentActive: Bool
    /// Selected annotations when annotations are being edited in sidebar.
    var selectedAnnotationsDuringEditing: Set<String>
    var focusOnSelectionIfNeeded: Bool
    var sidebarEditingEnabled: Bool
    var deletionEnabled: Bool
    var searchTerm: String?
    var filter: AnnotationsFilter?
    /// Frozen annotations of the document, sorted by sort index. `nil` until the document is loaded.
    var databaseAnnotations: Results<RItem>?
    var changes: Changes
    var outgoingAction: HtmlEpubAnnotationsOutputAction?

    init(
        kind: HtmlEpubReaderState.Kind,
        userId: Int,
        username: String,
        library: Library,
        appearance: ReaderSettings.Appearance,
        interfaceStyle: UIUserInterfaceStyle,
        selectedAnnotationKey: String? = nil,
        selectedAnnotationCommentActive: Bool = false,
        sidebarEditingEnabled: Bool = false,
        searchTerm: String? = nil,
        filter: AnnotationsFilter? = nil,
        databaseAnnotations: Results<RItem>? = nil,
        changes: Changes = []
    ) {
        self.kind = kind
        self.userId = userId
        self.username = username
        self.library = library
        self.appearance = appearance
        self.interfaceStyle = interfaceStyle
        sortedKeys = []
        snapshotKeys = nil
        isFilterAvailable = false
        updatedAnnotationKeys = nil
        self.selectedAnnotationKey = selectedAnnotationKey
        selectionFromSidebar = false
        self.selectedAnnotationCommentActive = selectedAnnotationCommentActive
        selectedAnnotationsDuringEditing = []
        focusOnSelectionIfNeeded = true
        self.sidebarEditingEnabled = sidebarEditingEnabled
        deletionEnabled = false
        self.searchTerm = searchTerm
        self.filter = filter
        self.databaseAnnotations = databaseAnnotations
        self.changes = changes
        outgoingAction = nil
    }

    mutating func cleanup() {
        changes = []
        updatedAnnotationKeys = nil
        focusOnSelectionIfNeeded = false
        selectionFromSidebar = false
        outgoingAction = nil
    }

    /// Keys of all annotations listed in the sidebar, ignoring `searchTerm` and `filter`.
    var unfilteredKeys: OrderedSet<String> {
        return snapshotKeys ?? sortedKeys
    }

    func annotation(for key: String) -> HtmlEpubDatabaseAnnotation? {
        return databaseAnnotations?.filter(.key(key)).first.flatMap({ HtmlEpubDatabaseAnnotation(item: $0) })
    }
}

extension HtmlEpubAnnotationsState: ReaderState {
    var allowsPageLabelEditing: Bool {
        return false
    }

    var selectedReaderAnnotation: ReaderAnnotation? {
        guard let selectedAnnotationKey else { return nil }
        return annotation(for: selectedAnnotationKey)
    }
}
