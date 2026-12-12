//
//  ReaderAnnotation.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 9/12/24.
//  Copyright © 2024 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

protocol ReaderAnnotation {
    var key: String { get }
    var type: AnnotationType { get }
    var pageLabel: String { get }
    var lineWidth: CGFloat? { get }
    var color: String { get }
    var comment: String { get }
    var text: String? { get }
    var fontSize: CGFloat? { get }
    var sortIndex: String { get }
    var dateAdded: Date { get }
    var dateModified: Date { get }
    var tags: [Tag] { get}
    /// `false` for annotations which exist only in the document, and can't be synced (e.g. PDF annotations not created in Zotero).
    var isSyncable: Bool { get }

    func author(displayName: String, username: String) -> String
    func isAuthor(currentUserId: Int) -> Bool
    func editability(currentUserId: Int, library: Library) -> AnnotationEditability
}

extension ReaderAnnotation {
    func editability(currentUserId: Int, library: Library) -> AnnotationEditability {
        return editability(currentUserId: currentUserId, libraryId: library.identifier, metadataEditable: library.metadataEditable)
    }

    /// Annotations of other users in group libraries can't be edited or deleted.
    func editability(currentUserId: Int, libraryId: LibraryIdentifier, metadataEditable: Bool) -> AnnotationEditability {
        guard metadataEditable else { return .notEditable }
        switch libraryId {
        case .custom:
            return .editable

        case .group:
            return isAuthor(currentUserId: currentUserId) ? .editable : .notEditable
        }
    }

    func matches(term: String?, filter: AnnotationsFilter?, displayName: String, username: String) -> Bool {
        let hasTerm = matchesTerm(term: term, displayName: displayName, username: username)
        let hasFilter: Bool
        if let filter {
            hasFilter = matchesFilter(filter: filter)
        } else {
            hasFilter = true
        }
        return hasTerm && hasFilter
    }

    private func matchesTerm(term: String?, displayName: String, username: String) -> Bool {
        guard let term else { return true }
        return key.lowercased() == term.lowercased() ||
               author(displayName: displayName, username: username).localizedCaseInsensitiveContains(term) ||
               comment.localizedCaseInsensitiveContains(term) ||
               (text ?? "").localizedCaseInsensitiveContains(term) ||
               tags.contains(where: { $0.name.localizedCaseInsensitiveContains(term) })
    }

    private func matchesFilter(filter: AnnotationsFilter) -> Bool {
        // TODO: cache this set, maybe cache and pass the intersections as well?
        let defaultColors = Set(AnnotationsConfig.allColors)
        let selectedDefaultColors = filter.colors.intersection(defaultColors)
        let selectedExtraColors = filter.colors.subtracting(defaultColors)

        let hasTag: Bool
        if filter.tagIds.isEmpty {
            hasTag = true
        } else if isSyncable {
            hasTag = tags.contains(where: { filter.tagIds.contains($0.id) })
        } else {
            return false
        }

        let hasColor: Bool
        if selectedDefaultColors.isEmpty && selectedExtraColors.isEmpty {
            hasColor = true
        } else if !isSyncable {
            hasColor = selectedDefaultColors.contains(color) || selectedExtraColors.contains(color)
        } else if !selectedDefaultColors.isEmpty {
            hasColor = selectedDefaultColors.contains(color)
        } else {
            return false
        }

        return hasTag && hasColor
    }
}
