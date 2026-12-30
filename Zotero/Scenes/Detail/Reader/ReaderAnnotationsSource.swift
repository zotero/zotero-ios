//
//  ReaderAnnotationsSource.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 30/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import OrderedCollections
import RealmSwift

/// Reader specific annotation handling, shared by the reader and its annotations sidebar: how annotations are looked up, which are listed in the sidebar,
/// and which can be merged. A source doesn't change while the reader is open, so it can be used from any queue. Database annotations, which do change, are passed in.
protocol ReaderAnnotationsSource {
    associatedtype Key: Hashable
    associatedtype Annotation

    /// Colors of listed annotations which are not stored in the database, offered by the filter after the default colors.
    var extraFilterColors: [String] { get }

    func annotation(for key: Key, databaseAnnotations: Results<RItem>?) -> Annotation?
    func readerAnnotation(for key: Key, databaseAnnotations: Results<RItem>?) -> ReaderAnnotation?
    /// Returns the keys of all annotations which can be listed in the sidebar, in the order they are listed, and whether filtering them makes sense.
    func allKeys(databaseAnnotations: Results<RItem>?) -> (keys: OrderedSet<Key>, isFilterAvailable: Bool)
    /// Indicates whether given annotations can be merged. Only used if merging is enabled in the sidebar configuration.
    func canMerge(keys: Set<Key>, databaseAnnotations: Results<RItem>?) -> Bool
}

extension ReaderAnnotationsSource {
    var extraFilterColors: [String] {
        return []
    }

    func canMerge(keys: Set<Key>, databaseAnnotations: Results<RItem>?) -> Bool {
        return false
    }
}

extension ReaderAnnotationsSource where Annotation: ReaderAnnotation {
    func readerAnnotation(for key: Key, databaseAnnotations: Results<RItem>?) -> ReaderAnnotation? {
        return annotation(for: key, databaseAnnotations: databaseAnnotations)
    }
}

/// Sidebar features which are enabled for a reader.
struct ReaderAnnotationsSidebarConfiguration {
    /// Annotations selected while editing can be merged.
    let mergingEnabled: Bool
}

/// Collects whether listed annotations can be filtered. Filtering makes sense only for at least two annotations, which have tags or differ in color.
struct AnnotationsFilterAvailability {
    private var colors: Set<String>
    private var hasTags: Bool

    /// - parameter colors: Colors of listed annotations which are known in advance, e.g. of annotations which are not stored in the database.
    init(colors: [String] = []) {
        self.colors = Set(colors)
        self.colors.remove("")
        hasTags = false
    }

    mutating func add(_ annotation: some ReaderAnnotation) {
        // Colors and tags are read only until one tag or two colors are found.
        guard !hasTags && colors.count < 2 else { return }
        hasTags = !annotation.tags.isEmpty
        // Annotations without a color have an empty one, which isn't offered for filtering.
        if !annotation.color.isEmpty {
            colors.insert(annotation.color)
        }
    }

    func isAvailable(annotationCount: Int) -> Bool {
        return annotationCount > 1 && (hasTags || colors.count > 1)
    }
}
