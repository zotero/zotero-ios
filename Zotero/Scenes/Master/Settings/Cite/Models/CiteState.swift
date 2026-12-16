//
//  CiteState.swift
//  Zotero
//
//  Created by Michal Rentka on 19.05.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import RealmSwift

struct CiteState: ViewModelState {
    enum Error: Swift.Error {
        case loading(Swift.Error)
        case addition(name: String, error: Swift.Error?)
        case deletion(name: String, error: Swift.Error)
        case invalidCustomStyle(filename: String)
        case customStyleIdInUse(name: String)
        case invalidParentStyle(name: String, parentId: String)
        case insecureParentStyle(name: String, parentId: String)
        case parentStyleDownload(name: String, parentId: String)
        case customParentStyleDependent(name: String)
        case repositoryStyleIdInUse(name: String, customName: String)
    }

    var styles: [Style] = []
    var error: Error?

    mutating func cleanup() {
        self.error = nil
    }
}
