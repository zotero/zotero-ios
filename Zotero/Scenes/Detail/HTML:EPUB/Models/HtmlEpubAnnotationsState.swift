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

typealias HtmlEpubAnnotationsAction = ReaderAnnotationsAction<String>
typealias HtmlEpubAnnotationsOutputAction = ReaderAnnotationsOutputAction<String>
typealias HtmlEpubAnnotationsActionHandler = ReaderAnnotationsActionHandler<HtmlEpubAnnotationsState>

struct HtmlEpubAnnotationsState: ViewModelState {
    let userId: Int
    let username: String
    let configuration: ReaderAnnotationsSidebarConfiguration
    let source: HtmlEpubAnnotationsSource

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
    var mergingEnabled: Bool
    /// Always empty, since annotations are not listed by page.
    var annotationPages: IndexSet
    var searchTerm: String?
    var filter: AnnotationsFilter?
    /// Frozen annotations of the document, sorted by sort index. `nil` until the document is loaded.
    var databaseAnnotations: Results<RItem>?
    var changes: ReaderAnnotationsChanges
    var outgoingAction: HtmlEpubAnnotationsOutputAction?

    init(
        userId: Int,
        username: String,
        configuration: ReaderAnnotationsSidebarConfiguration,
        source: HtmlEpubAnnotationsSource,
        library: Library,
        appearance: ReaderSettings.Appearance,
        interfaceStyle: UIUserInterfaceStyle,
        selectedAnnotationKey: String? = nil,
        selectedAnnotationCommentActive: Bool = false,
        sidebarEditingEnabled: Bool = false,
        searchTerm: String? = nil,
        filter: AnnotationsFilter? = nil,
        databaseAnnotations: Results<RItem>? = nil,
        changes: ReaderAnnotationsChanges = []
    ) {
        self.userId = userId
        self.username = username
        self.configuration = configuration
        self.source = source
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
        focusOnSelectionIfNeeded = false
        self.sidebarEditingEnabled = sidebarEditingEnabled
        deletionEnabled = false
        mergingEnabled = false
        annotationPages = IndexSet()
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
}

extension HtmlEpubAnnotationsState: ReaderAnnotationsState {
    var allowsPageLabelEditing: Bool {
        return false
    }
}
