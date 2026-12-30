//
//  ReaderControlStyle.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

enum ReaderControlStyle {
    @available(iOS 26.0, *)
    @MainActor
    static func makeGlass(corners: UICornerConfiguration) -> UIVisualEffectView {
        let effectView = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        effectView.cornerConfiguration = corners
        effectView.translatesAutoresizingMaskIntoConstraints = false
        return effectView
    }

    /// Animate the glass material itself. Fading its ancestor interferes with backdrop rendering.
    @available(iOS 26.0, *)
    @MainActor
    static func set(glass effectView: UIVisualEffectView, visible: Bool) {
        effectView.contentView.alpha = visible ? 1 : 0
        if visible != (effectView.effect != nil) {
            effectView.effect = visible ? UIGlassEffect(style: .regular) : nil
        }
    }

    static func pointerStyleProvider(circular: Bool = false) -> UIButton.PointerStyleProvider {
        return { button, effect, _ in
            // Keep the highlight inside the toolbar's cross-axis insets, even for the wider playback controls.
            let diameter = min(button.bounds.width, button.bounds.height, 44)
            let extra: CGFloat = circular || button.isSelected ? 0 : 6
            let vertical = (button.superview as? UIStackView)?.axis == .vertical
            let width = diameter + (vertical ? 0 : extra)
            let height = diameter + (vertical ? extra : 0)
            let bounds = button.bounds.insetBy(dx: (button.bounds.width - width) / 2, dy: (button.bounds.height - height) / 2)
            let rect = button.convert(bounds, to: effect.preview.target.container)
            return UIPointerStyle(effect: .highlight(effect.preview), shape: .roundedRect(rect, radius: diameter / 2))
        }
    }
}
