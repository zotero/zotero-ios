//
//  ReaderSettingsMenu.swift
//  Zotero
//
//  Created by Michal Rentka on 02.03.2022.
//  Copyright © 2022 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

/// Settings menu of the readers. Each setting is a section with its options, of which the current one is checked. The menu stays
/// open when an option is picked, so that more changes can be made. Readers replace the menu when their settings change, which
/// updates it while it's open.
enum ReaderSettingsMenu {
    struct Section {
        let title: String
        let imageName: String
        let actions: [UIAction]
    }

    static func createBarButtonItem(menu: UIMenu) -> UIBarButtonItem {
        let item = UIBarButtonItem(title: L10n.Accessibility.Pdf.settings, image: UIImage(systemName: "gearshape"), menu: menu)
        item.accessibilityLabel = L10n.Accessibility.Pdf.settings
        return item
    }

    /// Creates the menu with given settings `sections`, followed by `actions`.
    static func createMenu(sections: [Section], actions: [UIAction] = []) -> UIMenu {
        // A single setting shows its options right away, several are each a submenu showing the current option.
        let options: UIMenu.Options = sections.count == 1 ? [.displayInline, .singleSelection] : .singleSelection
        var elements: [UIMenuElement] = sections.map({ UIMenu(title: $0.title, image: UIImage(systemName: $0.imageName), options: options, children: $0.actions) })
        if !actions.isEmpty {
            elements.append(UIMenu(options: .displayInline, children: actions))
        }
        return UIMenu(children: elements)
    }

    static func section<Value: Equatable>(
        title: String,
        imageName: String,
        options: [(title: String, value: Value)],
        selected: Value,
        select: @escaping (Value) -> Void
    ) -> Section {
        let actions = options.map { option in
            UIAction(title: option.title, attributes: .keepsMenuPresented, state: option.value == selected ? .on : .off) { _ in
                guard option.value != selected else { return }
                select(option.value)
            }
        }
        return Section(title: title, imageName: imageName, actions: actions)
    }

    static func appearanceSection(selected: ReaderSettings.Appearance, select: @escaping (ReaderSettings.Appearance) -> Void) -> Section {
        return section(
            title: L10n.Pdf.Settings.Appearance.title,
            imageName: "circle.lefthalf.filled",
            options: [
                (L10n.Pdf.Settings.Appearance.lightMode, .light),
                (L10n.Pdf.Settings.Appearance.darkMode, .dark),
                (L10n.Pdf.Settings.Appearance.sepiaMode, .sepia),
                (L10n.Pdf.Settings.Appearance.auto, .automatic)
            ],
            selected: selected,
            select: select
        )
    }
}
