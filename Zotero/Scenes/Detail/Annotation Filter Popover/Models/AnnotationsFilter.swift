//
//  AnnotationsFilter.swift
//  Zotero
//
//  Created by Michal Rentka on 01.06.2022.
//  Copyright © 2022 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

struct AnnotationsFilter: Equatable {
    let colors: Set<String>
    /// Selected tags, kept so that they can be offered until they are deselected, even if no annotation has them anymore.
    let tags: [Tag]
    /// Ids of `tags`, by which annotations are matched.
    let tagIds: Set<Tag.ID>

    static let empty: Self = .init(colors: [], tags: [])

    init(colors: Set<String>, tags: [Tag]) {
        self.colors = colors
        self.tags = tags
        tagIds = Set(tags.map({ $0.id }))
    }

    /// Filters are equal if they select the same colors and tag ids, regardless of other tag properties, such as color.
    static func == (lhs: AnnotationsFilter, rhs: AnnotationsFilter) -> Bool {
        return lhs.colors == rhs.colors && lhs.tagIds == rhs.tagIds
    }
}
