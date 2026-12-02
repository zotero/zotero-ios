//
//  PDFSettingsState.swift
//  Zotero
//
//  Created by Michal Rentka on 04.03.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import PSPDFKitUI

struct PDFSettings {
    var transition: PageTransition
    var pageMode: PageMode
    var direction: ScrollDirection
    var pageFitting: PDFConfiguration.SpreadFitting
    var appearanceMode: ReaderSettings.Appearance
    var isFirstPageAlwaysSingle: Bool

    static var `default`: PDFSettings {
        return PDFSettings(
            transition: .scrollContinuous,
            pageMode: .automatic,
            direction: .horizontal,
            pageFitting: .adaptive,
            appearanceMode: .automatic,
            isFirstPageAlwaysSingle: true
        )
    }
}

extension PDFSettings {
    func createMenuSections(update: @escaping (PDFSettings) -> Void) -> [ReaderSettingsMenu.Section] {
        return [
            ReaderSettingsMenu.section(
                title: L10n.Pdf.Settings.PageTransition.title,
                imageName: "rectangle.portrait.on.rectangle.portrait.angled",
                options: [(L10n.Pdf.Settings.PageTransition.jump, .scrollPerSpread), (L10n.Pdf.Settings.PageTransition.continuous, .scrollContinuous)],
                selected: transition,
                select: { value in apply({ $0.transition = value }) }
            ),
            ReaderSettingsMenu.section(
                title: L10n.Pdf.Settings.PageMode.title,
                imageName: "rectangle.portrait.split.2x1",
                options: [(L10n.Pdf.Settings.PageMode.single, .single), (L10n.Pdf.Settings.PageMode.double, .double), (L10n.Pdf.Settings.PageMode.automatic, .automatic)],
                selected: pageMode,
                select: { value in apply({ $0.pageMode = value }) }
            ),
            ReaderSettingsMenu.section(
                title: L10n.Pdf.Settings.PageSpreads.title,
                imageName: "book",
                options: [(L10n.Pdf.Settings.PageSpreads.odd, false), (L10n.Pdf.Settings.PageSpreads.even, true)],
                selected: isFirstPageAlwaysSingle,
                select: { value in apply({ $0.isFirstPageAlwaysSingle = value }) }
            ),
            ReaderSettingsMenu.section(
                title: L10n.Pdf.Settings.ScrollDirection.title,
                imageName: "arrow.up.and.down.and.arrow.left.and.right",
                options: [(L10n.Pdf.Settings.ScrollDirection.horizontal, .horizontal), (L10n.Pdf.Settings.ScrollDirection.vertical, .vertical)],
                selected: direction,
                select: { value in apply({ $0.direction = value }) }
            ),
            ReaderSettingsMenu.section(
                title: L10n.Pdf.Settings.PageFitting.title,
                imageName: "aspectratio",
                options: [(L10n.Pdf.Settings.PageFitting.fit, .fit), (L10n.Pdf.Settings.PageFitting.fill, .fill), (L10n.Pdf.Settings.PageFitting.automatic, .adaptive)],
                selected: pageFitting,
                select: { value in apply({ $0.pageFitting = value }) }
            ),
            ReaderSettingsMenu.appearanceSection(selected: appearanceMode, select: { value in apply({ $0.appearanceMode = value }) })
        ]

        func apply(_ change: (inout PDFSettings) -> Void) {
            var settings = self
            change(&settings)
            update(settings)
        }
    }
}

extension PDFSettings: Codable {
    enum Keys: String, CodingKey {
        case direction, transition, appearanceMode, pageMode, pageFitting, isFirstPageAlwaysSingle
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let directionRaw = try container.decode(UInt.self, forKey: .direction)
        let transitionRaw = try container.decode(UInt.self, forKey: .transition)
        let appearanceRaw = try container.decode(UInt.self, forKey: .appearanceMode)
        let modeRaw = (try? container.decode(UInt.self, forKey: .pageMode)) ?? 2
        let fittingRaw = (try? container.decode(Int.self, forKey: .pageFitting)) ?? 2
        let isFirstPageAlwaysSingle = (try? container.decode(Bool.self, forKey: .isFirstPageAlwaysSingle)) ?? true

        self.direction = ScrollDirection(rawValue: directionRaw) ?? .horizontal
        self.transition = PageTransition(rawValue: transitionRaw) ?? .scrollPerSpread
        self.appearanceMode = ReaderSettings.Appearance(rawValue: appearanceRaw) ?? .automatic
        self.pageMode = PageMode(rawValue: modeRaw) ?? .automatic
        self.pageFitting = PDFConfiguration.SpreadFitting(rawValue: fittingRaw) ?? .adaptive
        self.isFirstPageAlwaysSingle = isFirstPageAlwaysSingle
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(self.direction.rawValue, forKey: .direction)
        try container.encode(self.transition.rawValue, forKey: .transition)
        try container.encode(self.appearanceMode.rawValue, forKey: .appearanceMode)
        try container.encode(self.pageMode.rawValue, forKey: .pageMode)
        try container.encode(self.pageFitting.rawValue, forKey: .pageFitting)
        try container.encode(self.isFirstPageAlwaysSingle, forKey: .isFirstPageAlwaysSingle)
    }
}
