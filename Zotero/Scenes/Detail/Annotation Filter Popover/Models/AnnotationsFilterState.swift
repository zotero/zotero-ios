//
//  AnnotationsFilterState.swift
//  Zotero
//
//  Created by Michal Rentka on 01.06.2022.
//  Copyright © 2022 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

struct AnnotationsFilterState: ViewModelState {
    struct Changes: OptionSet {
        typealias RawValue = UInt8

        let rawValue: UInt8

        static let colors = Changes(rawValue: 1 << 0)
        static let tags = Changes(rawValue: 1 << 1)
    }

    let availableColors: [String]
    let availableTags: [Tag]

    var colors: Set<String>
    var tags: [Tag] {
        didSet {
            guard tags != oldValue else { return }
            tagIds = Set(tags.map({ $0.id }))
        }
    }
    /// Ids of `tags`, updated whenever `tags` change.
    private(set) var tagIds: Set<Tag.ID>
    var changes: Changes

    init(filter: AnnotationsFilter?, availableColors: [String], availableTags: [Tag]) {
        colors = filter?.colors ?? []
        let tags = filter?.tags ?? []
        self.tags = tags
        tagIds = Set(tags.map({ $0.id }))
        self.availableColors = availableColors
        self.availableTags = availableTags
        changes = []
    }

    mutating func cleanup() {
        changes = []
    }
}
