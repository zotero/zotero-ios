//
//  ReaderSettings.swift
//  Zotero
//
//  Created by Michal Rentka on 01.03.2022.
//  Copyright © 2022 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

enum ReaderSettings {
    enum Appearance: UInt {
        case light
        case dark
        case sepia
        case automatic

        var userInterfaceStyle: UIUserInterfaceStyle {
            switch self {
            case .automatic:
                return .unspecified

            case .dark:
                return .dark

            case .light:
                return .light

            case .sepia:
                return .light
            }
        }
    }
}
