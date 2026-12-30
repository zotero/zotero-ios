//
//  TagPickerAction.swift
//  Zotero
//
//  Created by Michal Rentka on 28/02/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

enum TagPickerAction {
    case load
    case select(Tag.ID)
    case deselect(Tag.ID)
    case search(String)
    case add(String)
}
