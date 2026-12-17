//
//  PDFAnnotationsState.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 10/03/2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import OrderedCollections
import PSPDFKit
import RealmSwift

typealias PDFAnnotationsAction = ReaderAnnotationsAction<PDFReaderAnnotationKey>
typealias PDFAnnotationsOutputAction = ReaderAnnotationsOutputAction<PDFReaderAnnotationKey>
typealias PDFAnnotationsActionHandler = ReaderAnnotationsActionHandler<PDFAnnotationsState>

struct PDFAnnotationsState: ViewModelState {
    let key: String
    let document: PSPDFKit.Document
    let userId: Int
    let username: String
    let configuration: ReaderAnnotationsSidebarConfiguration
    let source: PDFAnnotationsSource

    var library: Library
    var appearance: ReaderSettings.Appearance
    var interfaceStyle: UIUserInterfaceStyle
    var sortedKeys: OrderedSet<PDFReaderAnnotationKey>
    var allKeys: OrderedSet<PDFReaderAnnotationKey>
    var hiddenKeys: Set<PDFReaderAnnotationKey>
    var annotationPages: IndexSet
    /// `true` if the listed annotations are at least two and have tags or differ in color, so that filtering them makes sense.
    var isFilterAvailable: Bool
    var updatedAnnotationKeys: [PDFReaderAnnotationKey]?
    var selectedAnnotationKey: PDFReaderAnnotationKey?
    var selectionFromSidebar: Bool
    var selectedAnnotationCommentActive: Bool
    var selectedAnnotationsDuringEditing: Set<PDFReaderAnnotationKey>
    var focusOnSelectionIfNeeded: Bool
    var sidebarEditingEnabled: Bool
    var deletionEnabled: Bool
    var mergingEnabled: Bool
    var searchTerm: String?
    var filter: AnnotationsFilter?
    var databaseAnnotations: Results<RItem>?
    var changes: ReaderAnnotationsChanges
    var outgoingAction: PDFAnnotationsOutputAction?

    init(
        key: String,
        document: PSPDFKit.Document,
        userId: Int,
        username: String,
        configuration: ReaderAnnotationsSidebarConfiguration,
        source: PDFAnnotationsSource,
        library: Library,
        appearance: ReaderSettings.Appearance,
        interfaceStyle: UIUserInterfaceStyle,
        annotationPages: IndexSet = IndexSet(),
        selectedAnnotationKey: PDFReaderAnnotationKey? = nil,
        selectedAnnotationCommentActive: Bool = false,
        sidebarEditingEnabled: Bool = false,
        searchTerm: String? = nil,
        filter: AnnotationsFilter? = nil,
        databaseAnnotations: Results<RItem>? = nil,
        changes: ReaderAnnotationsChanges = []
    ) {
        self.key = key
        self.document = document
        self.userId = userId
        self.username = username
        self.configuration = configuration
        self.source = source
        self.library = library
        self.appearance = appearance
        self.interfaceStyle = interfaceStyle
        self.annotationPages = annotationPages
        self.updatedAnnotationKeys = nil
        self.selectedAnnotationKey = selectedAnnotationKey
        self.selectionFromSidebar = false
        self.selectedAnnotationCommentActive = selectedAnnotationCommentActive
        selectedAnnotationsDuringEditing = []
        self.sidebarEditingEnabled = sidebarEditingEnabled
        deletionEnabled = false
        mergingEnabled = false
        self.searchTerm = searchTerm
        self.filter = filter
        self.databaseAnnotations = databaseAnnotations
        self.sortedKeys = []
        allKeys = []
        hiddenKeys = []
        isFilterAvailable = false
        self.changes = changes
        self.outgoingAction = nil
        focusOnSelectionIfNeeded = false
    }

    mutating func cleanup() {
        changes = []
        updatedAnnotationKeys = nil
        focusOnSelectionIfNeeded = false
        selectionFromSidebar = false
        outgoingAction = nil
    }
}

extension PDFAnnotationsState: ReaderAnnotationsState {
    var allowsPageLabelEditing: Bool {
        return true
    }
}
