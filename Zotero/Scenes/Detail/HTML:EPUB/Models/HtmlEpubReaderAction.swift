//
//  HtmlEpubReaderAction.swift
//  Zotero
//
//  Created by Michal Rentka on 14.09.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

enum HtmlEpubReaderAction {
    /// UIKit dismissed the annotation popover. The annotation stays selected, so that it can still be resized in the document.
    case annotationPopoverDismissed
    case changeIdleTimerDisabled(Bool)
    case createAnnotationFromSelection(AnnotationType)
    case deinitialiseReader
    case deselectSelectedAnnotation
    /// The document deselected the annotation, e.g. after a tap outside of it, so the sidebar deselects it as well.
    case deselectSelectedAnnotationFromDocument
    /// Ends a read aloud highlight session. `annotation` is the annotation reported by the reader, which is stored in the database, `nil` when the session was discarded. `key` is the key of
    /// the session annotation, if the reader already assigned one, whose saves are ignored from now on.
    case endReadAloudAnnotationSession(annotation: [String: Any]?, key: String?)
    case filterAnnotations(searchTerm: String?, filter: AnnotationsFilter?)
    /// Scrolls the document to the selected annotation if it's not visible already.
    case focusSelectedAnnotationInDocument
    case initialiseReader
    case loadDocument
    case parseAndCacheComment(key: String, comment: String)
    case parseAndCacheText(key: String, text: String, font: UIFont)
    case parseOutline(data: [String: Any])
    case processDocumentSearchResults(data: [String: Any])
    case removeAnnotation(String)
    case removeAnnotations(Set<String>)
    case saveAnnotations([String: Any])
    case searchDocument(String)
    case selectAnnotationFromSidebar(key: String)
    case selectAnnotationFromDocument(key: String)
    case setColor(key: String, color: String)
    case setComment(key: String, comment: NSAttributedString)
    case setCommentActive(Bool)
    case setCurrentOutline(id: UUID)
    case setSelectedTextParams([String: Any])
    case setSettings(HtmlEpubSettings)
    case setSidebarEditingEnabled(Bool)
    case setTags(key: String, tags: [Tag])
    case setToolOptions(color: String?, size: CGFloat?, tool: AnnotationTool)
    case setViewState([String: Any])
    case setViewStats([String: Any])
    case showAnnotationPopover(key: String, rect: CGRect)
    /// Starts a read aloud highlight session. Saves of the annotation created by the reader for the session are ignored until the session ends.
    case startReadAloudAnnotationSession
    case toggleTool(AnnotationTool)
    case updateAnnotationProperties(
        key: String,
        type: AnnotationType,
        color: String,
        lineWidth: CGFloat,
        highlightText: NSAttributedString,
        highlightFont: UIFont
    )
    case userInterfaceStyleChanged(UIUserInterfaceStyle)
    case resetZoom
    case setDefaultScale
}
