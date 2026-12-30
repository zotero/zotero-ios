//
//  GeneralSettingsAction.swift
//  Zotero
//
//  Created by Michal Rentka on 11.10.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

enum GeneralSettingsAction {
    case setShowSubcollectionItems(Bool)
    case setShowCollectionItemCounts(Bool)
    case setOpenLinksInExternalBrowser(Bool)
    case setSpotlightIndexEnabled(Bool)
    case setAutoEmptyTrashThreshold(Int)
}
