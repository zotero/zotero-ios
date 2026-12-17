//
//  CheckboxButton.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 13/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

final class CheckboxButton: UIButton {
    var selectedBackgroundColor: UIColor = Asset.Colors.zoteroBlue.color
    var deselectedBackgroundColor: UIColor = .clear
    var selectedTintColor: UIColor = .white
    var deselectedTintColor: UIColor = Asset.Colors.zoteroBlue.color

    override var isSelected: Bool {
        didSet {
            setNeedsUpdateConfiguration()
        }
    }

    init(image: UIImage?, contentInsets: NSDirectionalEdgeInsets, cornerStyle: UIButton.Configuration.CornerStyle = .fixed) {
        super.init(frame: .zero)

        var configuration = UIButton.Configuration.plain()
        configuration.cornerStyle = cornerStyle
        if cornerStyle == .fixed {
            configuration.background.cornerRadius = 4
        }
        configuration.image = image
        configuration.contentInsets = contentInsets
        self.configuration = configuration

        configurationUpdateHandler = { button in
            guard let button = button as? CheckboxButton, var configuration = button.configuration else { return }
            configuration.background.backgroundColor = button.isSelected ? button.selectedBackgroundColor : button.deselectedBackgroundColor
            if button.isSelected {
                configuration.baseForegroundColor = button.selectedTintColor
            } else {
                configuration.baseForegroundColor = button.isEnabled ? button.deselectedTintColor : .gray
            }
            button.configuration = configuration
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
