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

    private let useLayerBackground: Bool

    override var isSelected: Bool {
        didSet {
            setNeedsUpdateConfiguration()
        }
    }

    init(image: UIImage?, contentInsets: NSDirectionalEdgeInsets, cornerStyle: UIButton.Configuration.CornerStyle = .fixed) {
        // Capsule-styled buttons use the view's own layer for the background so callers can control `layer.maskedCorners` to round individual corners.
        useLayerBackground = (cornerStyle == .capsule)
        super.init(frame: .zero)

        var configuration = UIButton.Configuration.plain()
        if useLayerBackground {
            configuration.cornerStyle = .fixed
            // Keep the configuration's selected fill from covering the layer.
            configuration.background.backgroundColor = .clear
            layer.masksToBounds = true
        } else {
            configuration.cornerStyle = cornerStyle
            if cornerStyle == .fixed {
                var background = configuration.background
                background.cornerRadius = 4
                configuration.background = background
            }
        }
        configuration.image = image
        configuration.contentInsets = contentInsets
        self.configuration = configuration

        configurationUpdateHandler = { button in
            guard let button = button as? CheckboxButton, var configuration = button.configuration else { return }
            let bgColor = button.isSelected ? button.selectedBackgroundColor : button.deselectedBackgroundColor
            if button.useLayerBackground {
                // A layer color doesn't adapt to the interface style by itself, so it's resolved with the button's traits.
                button.layer.backgroundColor = bgColor.resolvedColor(with: button.traitCollection).cgColor
            } else {
                configuration.background.backgroundColor = bgColor
            }
            if button.isSelected {
                configuration.baseForegroundColor = button.selectedTintColor
            } else {
                configuration.baseForegroundColor = button.isEnabled ? button.deselectedTintColor : .gray
            }
            button.configuration = configuration
        }

        if useLayerBackground {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (button: CheckboxButton, _: UITraitCollection) in
                button.setNeedsUpdateConfiguration()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if useLayerBackground {
            layer.cornerRadius = bounds.height / 2
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
