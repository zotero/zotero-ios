//
//  AnnotationToolbarLayout.swift
//  Zotero
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

struct AnnotationToolbarLayout {
    static let playbackLength: CGFloat = 150
    static let compactInset: CGFloat = 12
    static let regularInset: CGFloat = 20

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

    // MARK: - Fitting

    struct Fit: Equatable {
        enum Picker {
            case hidden, button, menu
        }

        let isCompact: Bool
        let picker: Picker
        let visibleTools: [Int]
        let showsMore: Bool
        let undoRedoInMenu: Bool
        let playbackInMenu: Bool
    }

    var buttonSize: CGFloat {
        return thickness - 2 * crossAxisInset
    }

    /// The smallest toolbar has More, Close and the drag handle.
    var minimumLength: CGFloat {
        return fixedLength(compact: true, undoRedo: false, playback: false, picker: false) + buttonSize
    }

    func requiredLength(toolCount: Int, undoRedo: Bool, playback: Bool, picker: Bool, compact: Bool) -> CGFloat {
        let fixed = fixedLength(compact: compact, undoRedo: undoRedo, playback: playback, picker: picker)
        return fixed + CGFloat(toolCount) * buttonSize + CGFloat(max(0, toolCount - 1)) * buttonSpacing(isCompact: compact)
    }

    func fit(availableLength: CGFloat, toolCount: Int, selectedIndex: Int?, undoRedo: Bool, playback: Bool) -> Fit {
        let picker = selectedIndex != nil
        let regularLength = requiredLength(toolCount: toolCount, undoRedo: undoRedo, playback: playback, picker: picker, compact: false)
        let compact = availableLength < regularLength
        let spacing = buttonSpacing(isCompact: compact)

        // Keep at least one tool directly accessible before spending two slots on Undo and Redo.
        let withUndoRedo = requiredLength(toolCount: min(2, toolCount), undoRedo: true, playback: playback, picker: picker, compact: compact)
        let undoRedoInMenu = undoRedo && availableLength < withUndoRedo
        let playbackInMenu = playback && slots(undoRedo: false, playback: true, picker: picker) < 1
        let pickerInMenu = picker && slots(undoRedo: false, playback: false, picker: true) < 1
        let capacity = slots(undoRedo: undoRedo && !undoRedoInMenu, playback: playback && !playbackInMenu, picker: picker && !pickerInMenu)
        let showsMore = capacity < toolCount || undoRedoInMenu || playbackInMenu || pickerInMenu
        let count = min(toolCount, max(0, capacity - (showsMore ? 1 : 0)))
        var visible = Array(0..<count)
        if let selectedIndex, selectedIndex >= count, count > 0 {
            visible[count - 1] = selectedIndex
        }
        return Fit(
            isCompact: compact,
            picker: picker ? (pickerInMenu ? .menu : .button) : .hidden,
            visibleTools: visible,
            showsMore: showsMore,
            undoRedoInMenu: undoRedoInMenu,
            playbackInMenu: playbackInMenu
        )

        func slots(undoRedo: Bool, playback: Bool, picker: Bool) -> Int {
            let fixed = fixedLength(compact: compact, undoRedo: undoRedo, playback: playback, picker: picker)
            return max(0, Int(floor((availableLength - fixed + spacing) / (buttonSize + spacing))))
        }
    }

    func fittedLength(availableLength: CGFloat, toolCount: Int, selectedIndex: Int?, undoRedo: Bool, playback: Bool) -> CGFloat {
        let fit = fit(availableLength: availableLength, toolCount: toolCount, selectedIndex: selectedIndex, undoRedo: undoRedo, playback: playback)
        return requiredLength(
            toolCount: fit.visibleTools.count + (fit.showsMore ? 1 : 0),
            undoRedo: undoRedo && !fit.undoRedoInMenu,
            playback: playback && !fit.playbackInMenu,
            picker: fit.picker == .button,
            compact: fit.isCompact
        )
    }

    func toolsStart(playback: Bool) -> CGFloat {
        return playback ? leadingViewInset + Self.playbackLength + leadingViewToToolsGap : toolsInset
    }

    /// Everything except the row of tools, including the minimum gap before the trailing actions.
    private func fixedLength(compact: Bool, undoRedo: Bool, playback: Bool, picker: Bool) -> CGFloat {
        let start = toolsStart(playback: playback)
        let actions: CGFloat = undoRedo ? 4 : 2
        let end = actions * buttonSize + (actions - 1) * buttonSpacing(isCompact: compact) + additionalInset
        return start + end + toolsToAdditionalGap(isCompact: compact) + (picker ? buttonSize + pickerToToolsGap(isCompact: compact) : 0)
    }

    // MARK: - Pointer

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
