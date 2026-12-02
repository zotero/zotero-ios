//
//  ReaderSettingsMenu.swift
//  Zotero
//
//  Created by Michal Rentka on 02.03.2022.
//  Copyright © 2022 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

/// Settings menu of the readers. Each setting is a section with its options, of which the current one is checked.
enum ReaderSettingsMenu {
    struct Section {
        let title: String
        let imageName: String
        let actions: [UIAction]
    }

    /// Creates the settings bar button item. `sections` and `actions` are created each time the menu is shown, so that
    /// it always reflects the current state. `actions` are shown below the settings.
    static func createBarButtonItem(sections: @escaping () -> [Section], actions: @escaping () -> [UIAction] = { [] }) -> UIBarButtonItem {
        let elements = UIDeferredMenuElement.uncached { completion in
            var elements: [UIMenuElement] = createMenus(from: sections())
            let actions = actions()
            if !actions.isEmpty {
                elements.append(UIMenu(options: .displayInline, children: actions))
            }
            completion(elements)
        }
        let item = UIBarButtonItem(title: L10n.Accessibility.Pdf.settings, image: UIImage(systemName: "gearshape"), menu: UIMenu(children: [elements]))
        item.accessibilityLabel = L10n.Accessibility.Pdf.settings
        return item

        func createMenus(from sections: [Section]) -> [UIMenu] {
            // A single setting shows its options right away, several are each a submenu showing the current option.
            let options: UIMenu.Options = sections.count == 1 ? [.displayInline, .singleSelection] : .singleSelection
            return sections.map({ UIMenu(title: $0.title, image: UIImage(systemName: $0.imageName), options: options, children: $0.actions) })
        }
    }

    static func section<Value: Equatable>(
        title: String,
        imageName: String,
        options: [(title: String, value: Value)],
        selected: Value,
        select: @escaping (Value) -> Void
    ) -> Section {
        let actions = options.map { option in
            UIAction(title: option.title, state: option.value == selected ? .on : .off) { _ in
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
