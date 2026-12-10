//
//  HtmlEpubSettings.swift
//  Zotero
//
//  Created by Michal Rentka on 15.11.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

struct HtmlEpubSettings {
    var appearance: ReaderSettings.Appearance

    static var `default`: HtmlEpubSettings {
        return HtmlEpubSettings(appearance: .automatic)
    }

    func createMenuSections(update: @escaping (HtmlEpubSettings) -> Void) -> [ReaderSettingsMenu.Section] {
        return [ReaderSettingsMenu.appearanceSection(selected: appearance, select: { update(HtmlEpubSettings(appearance: $0)) })]
    }
}

extension HtmlEpubSettings: Codable {
    enum Keys: String, CodingKey {
        case appearance
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let appearanceRaw = try container.decode(UInt.self, forKey: .appearance)
        appearance = ReaderSettings.Appearance(rawValue: appearanceRaw) ?? .automatic
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(appearance.rawValue, forKey: .appearance)
    }
}
