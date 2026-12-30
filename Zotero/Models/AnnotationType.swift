//
//  AnnotationType.swift
//  Zotero
//
//  Created by Michal Rentka on 16/09/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

enum AnnotationType: String, CaseIterable, Sendable {
    case note
    case highlight
    case image
    case ink
    case underline
    case freeText = "text"

    /// Whether annotations of this type show a rendered preview image instead of their text.
    var hasPreview: Bool {
        switch self {
        case .image, .ink, .freeText:
            return true

        case .note, .highlight, .underline:
            return false
        }
    }

    #if MAINAPP
    var colors: [String] {
        return AnnotationsConfig.colors(for: self)
    }
    #endif
}
