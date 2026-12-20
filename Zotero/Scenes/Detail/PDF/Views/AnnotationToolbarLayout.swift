//
//  AnnotationToolbarLayout.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

struct AnnotationToolbarLayout {
    static let minimumWidth: CGFloat = 300
    static let compactHeightLimit: CGFloat = 650
    static let estimatedVerticalHeight: CGFloat = 500
    static let compactInset: CGFloat = 12
    static let regularInset: CGFloat = 20
    static let dragHandleLength: CGFloat = 50

    static let horizontal: AnnotationToolbarLayout = {
        if #available(iOS 26.0, *) {
            return AnnotationToolbarLayout(toolsInset: 10, additionalInset: 10, leadingViewToToolsGap: 8, regularToolsToAdditionalGap: 12)
        } else {
            return AnnotationToolbarLayout(toolsInset: 20, additionalInset: 15, leadingViewToToolsGap: 8, regularToolsToAdditionalGap: 20)
        }
    }()

    static let vertical: AnnotationToolbarLayout = {
        if #available(iOS 26.0, *) {
            return AnnotationToolbarLayout(toolsInset: 10, additionalInset: 10, leadingViewToToolsGap: 20, regularToolsToAdditionalGap: 52)
        } else {
            return AnnotationToolbarLayout(toolsInset: 15, additionalInset: 8, leadingViewToToolsGap: 20, regularToolsToAdditionalGap: 20)
        }
    }()

    static var horizontalBarPadding: CGFloat {
        if #available(iOS 26.0, *) {
            return 4
        } else {
            return 0
        }
    }

    static var horizontalBarHeight: CGFloat {
        horizontal.thickness + 2 * horizontalBarPadding
    }

    /// Height at the top or width at the sides. The square buttons fill this dimension minus the cross-axis insets.
    var thickness: CGFloat {
        if #available(iOS 26.0, *) {
            return 54
        }
        return UIDevice.current.userInterfaceIdiom == .pad ? 50 : 44
    }

    var buttonContentInsets: NSDirectionalEdgeInsets {
        let inset: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 4 : 2
        return NSDirectionalEdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset)
    }

    var crossAxisInset: CGFloat {
        if #available(iOS 26.0, *) {
            return 5
        } else {
            return 8
        }
    }

    let toolsInset: CGFloat
    let additionalInset: CGFloat
    let leadingViewInset: CGFloat = 15
    let leadingViewToToolsGap: CGFloat
    let regularToolsToAdditionalGap: CGFloat

    func toolsToAdditionalGap(isCompact: Bool) -> CGFloat {
        if #available(iOS 26.0, *), isCompact {
            return 12
        } else {
            return regularToolsToAdditionalGap
        }
    }

    func buttonSpacing(isCompact: Bool) -> CGFloat {
        if #available(iOS 26.0, *) {
            return isCompact ? 4 : 10
        } else {
            return isCompact ? 8 : 12
        }
    }

    func pickerToToolsGap(isCompact: Bool) -> CGFloat {
        if #available(iOS 26.0, *) {
            return buttonSpacing(isCompact: isCompact)
        } else {
            return isCompact ? 4 : 8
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
