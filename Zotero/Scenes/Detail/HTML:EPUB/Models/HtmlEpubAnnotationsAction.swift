//
//  HtmlEpubAnnotationsAction.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 29/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RealmSwift

enum HtmlEpubAnnotationsAction {
    case initializeSortedKeys
    case setAnnotations(
        changedAnnotationKeys: [String]?,
        selectedAnnotationKey: String?,
        selectionFromDocument: Bool,
        databaseAnnotations: Results<RItem>?
    )
    case setSelection(
        selectedAnnotationKey: String?,
        selectionFromDocument: Bool
    )
    case setCommentActive(Bool)
    case setSidebarEditingEnabled(Bool)
    case selectAnnotationDuringEditing(String)
    case deselectAnnotationDuringEditing(String)
    case removeSelectedAnnotations
    case setSearchTerm(String)
    case setFilter(AnnotationsFilter?)
    case setLibrary(Library)
    case setAppearance(settings: HtmlEpubSettings, interfaceStyle: UIUserInterfaceStyle)
    case setSettings(HtmlEpubSettings)
    case send(HtmlEpubAnnotationsOutputAction)
}

/// Changes requested by the sidebar, which are performed by the reader.
enum HtmlEpubAnnotationsOutputAction {
    case setTags(key: String, tags: [Tag])
    case updateAnnotationProperties(
        key: String,
        type: AnnotationType,
        color: String,
        lineWidth: CGFloat,
        highlightText: NSAttributedString,
        highlightFont: UIFont
    )
    case removeAnnotation(String)
    case setComment(key: String, comment: NSAttributedString)
    case removeAnnotations(Set<String>)
}
