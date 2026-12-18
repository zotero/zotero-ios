//
//  CollapsibleTextView.swift
//  Zotero
//
//  Created by Michal Rentka on 09/04/2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

final class CollapsibleTextView: UITextView {
    static let toggleURL = URL(string: "zotero://toggle-collapse")!

    var collapsedNumberOfLines: Int = 0
    var showMoreString: NSAttributedString?
    var showLessString: NSAttributedString?
    var onToggle: (() -> Void)?

    private var isCollapsed = false
    private var hasCollapsedVersion = false
    private var collapsedString: NSAttributedString?
    private var expandedString: NSAttributedString?
    private var originalString: NSAttributedString?
    private var maxWidth: CGFloat = 0
    private var collapsedContextMenuInteraction: UIContextMenuInteraction?
    private weak var toggleTapGestureRecognizer: UITapGestureRecognizer?
    private let toggleTapDelegate = ToggleTapDelegate()

    private var isShowingCollapsedVersion: Bool {
        return isCollapsed && hasCollapsedVersion
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        setupTextView()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupTextView()
    }

    override var canBecomeFirstResponder: Bool {
        // Disable text selection while collapsed; link taps still work because they don't require first-responder.
        return !isShowingCollapsedVersion && super.canBecomeFirstResponder
    }

    private func setupTextView() {
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        textContainerInset = .zero
        self.textContainer.lineFragmentPadding = 0
        backgroundColor = .clear
        delegate = self
        linkTextAttributes = [.foregroundColor: Asset.Colors.zoteroBlue.color]

        let toggleTap = UITapGestureRecognizer(target: self, action: #selector(handleToggleTap))
        toggleTapDelegate.textView = self
        toggleTap.delegate = toggleTapDelegate
        addGestureRecognizer(toggleTap)
        toggleTapGestureRecognizer = toggleTap
    }

    @objc private func handleToggleTap() {
        // Link taps wait for UITextView's double-tap recognizer to fail. Reset the text view's recognizers so the pending link tap doesn't toggle again.
        for recognizer in gestureRecognizers ?? [] where recognizer !== toggleTapGestureRecognizer && recognizer.isEnabled {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
        onToggle?()
    }

    fileprivate func isOnToggleLink(_ point: CGPoint) -> Bool {
        guard let attributedText, attributedText.length > 0 else { return false }
        var isOnLink = false
        attributedText.enumerateAttribute(.link, in: NSRange(location: 0, length: attributedText.length)) { value, range, stop in
            guard (value as? URL) == Self.toggleURL else { return }
            stop.pointee = true
            guard let start = position(from: beginningOfDocument, offset: range.location),
                  let end = position(from: start, offset: range.length),
                  let textRange = textRange(from: start, to: end)
            else { return }
            isOnLink = selectionRects(for: textRange).contains(where: { $0.rect.insetBy(dx: -8, dy: -8).contains(point) })
        }
        return isOnLink
    }

    func set(text: NSAttributedString, isCollapsed: Bool, maxWidth: CGFloat) {
        if (originalString != text) || (self.maxWidth != maxWidth) {
            createStrings(from: text, maxWidth: maxWidth)
            originalString = text
            self.maxWidth = maxWidth
        }
        attributedText = isCollapsed ? collapsedString : expandedString
        self.isCollapsed = isCollapsed
        updateCollapsedInteraction()

        func createStrings(from text: NSAttributedString, maxWidth: CGFloat) {
            if let string = createCollapsedString(from: text, maxWidth: maxWidth) {
                collapsedString = string
                expandedString = createExpandedString(from: text, maxWidth: maxWidth) ?? text
                hasCollapsedVersion = true
            } else {
                collapsedString = text
                expandedString = text
                hasCollapsedVersion = false
            }

            func createCollapsedString(from string: NSAttributedString, maxWidth: CGFloat) -> NSAttributedString? {
                guard let showMoreString, !string.string.isEmpty, collapsedNumberOfLines > 0 else { return nil }
                return fit(attributedString: showMoreString, toLastLineOf: string, lineLimit: collapsedNumberOfLines, maxWidth: maxWidth)
            }

            func createExpandedString(from string: NSAttributedString, maxWidth: CGFloat) -> NSAttributedString? {
                guard let showLessString else { return nil }
                return fit(attributedString: showLessString, toLastLineOf: string, lineLimit: nil, maxWidth: maxWidth)
            }
        }
    }

    private func updateCollapsedInteraction() {
        if isShowingCollapsedVersion {
            if isFirstResponder {
                selectedTextRange = nil
                resignFirstResponder()
            }
            if collapsedContextMenuInteraction == nil {
                let interaction = UIContextMenuInteraction(delegate: self)
                addInteraction(interaction)
                collapsedContextMenuInteraction = interaction
            }
        } else if let interaction = collapsedContextMenuInteraction {
            removeInteraction(interaction)
            collapsedContextMenuInteraction = nil
        }
    }

    private func fit(attributedString stringToFit: NSAttributedString, toLastLineOf string: NSAttributedString, lineLimit: Int?, maxWidth: CGFloat) -> NSAttributedString? {
        guard let lines = string.lines(for: maxWidth) else { return nil }
        guard let limit = lineLimit else {
            // Since there is no limit we just append the string to fit and return it, so we don't trim unnecessarily any actual contents if the last line is close to the maxWidth.
            let result = NSMutableAttributedString()
            result.append(string)
            result.append(stringToFit)
            if let paragraphStyle = string.attributes(at: 0, effectiveRange: nil)[.paragraphStyle] as? NSParagraphStyle {
                result.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: result.length))
            }
            return result
        }

        if lines.count <= limit {
            // The lines are less than or equal to the limit, so it fits as is.
            return nil
        }

        let lastLine = lines[limit - 1]
        let lastLineWithFittedString = line(string.attributedString(for: lastLine), withFittedString: stringToFit, maxWidth: maxWidth)
        let result = NSMutableAttributedString()
        for index in 0..<(limit - 1) {
            result.append(string.attributedString(for: lines[index]))
        }
        result.append(lastLineWithFittedString)
        if let paragraphStyle = string.attributes(at: 0, effectiveRange: nil)[.paragraphStyle] as? NSParagraphStyle {
            result.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: result.length))
        }

        return result

        /// Create a new `NSAttributedString` from `line` by trimming last words until the remaining string appended with `string` fits one line with current label width.
        /// - parameter line: Original line.
        /// - parameter string: String which is appended to the end of the line.
        /// - returns: A new string, derived from `line`, which fits one line and has `string` appended at the end.
        func line(_ line: NSAttributedString, withFittedString string: NSAttributedString, maxWidth: CGFloat) -> NSAttributedString {
            // Check whether the `fittedString` fits into the line as a whole
            var newLine: NSAttributedString

            // If last character of whole line is a white space, remove it
            if line.string[line.string.index(line.string.endIndex, offsetBy: -1)] == " " {
                newLine = line.attributedSubstring(from: NSRange(location: 0, length: line.length - 1)).appendingString(string)
            } else {
                newLine = line.appendingString(string)
            }

            if text(newLine, fitsWidth: maxWidth) {
                return newLine
            }

            // If it doesn't fit, go word by word and check whether it fits without given word
            let nsString = line.string as NSString
            nsString.enumerateSubstrings(in: NSRange(location: 0, length: line.length), options: [.byWords, .reverse]) { _, subrange, _, stop in
                let length: Int
                if subrange.location == 0 {
                    length = 0
                } else if nsString.substring(with: NSRange(location: subrange.location - 1, length: 1)) == " " {
                    // If last character before this word is a white space, skip it
                    length = subrange.location - 1
                } else {
                    length = subrange.location
                }

                newLine = line.attributedSubstring(from: NSRange(location: 0, length: length)).appendingString(string)

                if text(newLine, fitsWidth: maxWidth) {
                    stop.pointee = true
                }
            }

            return newLine

            /// Check whether given text fits current width of label
            /// - parameter text: Text to check whether it fits
            /// - returns: `true` if it fits, `false` otherwise
            func text(_ text: NSAttributedString, fitsWidth maxWidth: CGFloat) -> Bool {
                let lineHeight: CGFloat

                if let paragraphStyle = text.attributes(at: 0, effectiveRange: nil)[.paragraphStyle] as? NSParagraphStyle,
                   paragraphStyle.maximumLineHeight > 0 {
                    lineHeight = paragraphStyle.maximumLineHeight
                } else {
                    let font = (text.attributes(at: 0, effectiveRange: nil)[.font] as? UIFont) ?? self.font
                    lineHeight = font?.lineHeight ?? 0
                }

                let size = CGSize(width: maxWidth, height: .greatestFiniteMagnitude)
                let height = text.boundingRect(with: size, options: [.usesLineFragmentOrigin], context: nil).size.height
                return height <= lineHeight
            }
        }
    }
}

private final class ToggleTapDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var textView: CollapsibleTextView?

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let textView else { return false }
        return textView.isOnToggleLink(gestureRecognizer.location(in: textView))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }
}

extension CollapsibleTextView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let text = originalString?.string, !text.isEmpty else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(title: "", children: [
                UIAction(title: L10n.copy) { _ in
                    UIPasteboard.general.string = text
                }
            ])
        }
    }
}

extension CollapsibleTextView: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        if URL == Self.toggleURL {
            if interaction == .invokeDefaultAction {
                onToggle?()
            }
            return false
        }
        return true
    }

    @available(iOS 17.0, *)
    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        if case .link(let url) = textItem.content, url == Self.toggleURL {
            return UIAction { [weak self] _ in self?.onToggle?() }
        }
        return defaultAction
    }

    @available(iOS 17.0, *)
    func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
        if case .link(let url) = textItem.content, url == Self.toggleURL {
            return nil
        }
        return .init(menu: defaultMenu)
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        // The trailing toggle link (" show less") is appended to the displayed text and would otherwise be selectable along with the body. Trim selection back to the original text so the link can't be selected.
        guard let originalLength = originalString?.length else { return }
        let selected = textView.selectedRange
        guard selected.length > 0, selected.location + selected.length > originalLength else { return }
        let clippedLocation = min(selected.location, originalLength)
        let clippedLength = originalLength - clippedLocation
        let clipped = NSRange(location: clippedLocation, length: clippedLength)
        if clipped != selected {
            textView.selectedRange = clipped
        }
    }
}

fileprivate extension NSAttributedString {
    func lines(for width: CGFloat) -> [CTLine]? {
        let path = UIBezierPath(rect: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
        let frameSetterRef = CTFramesetterCreateWithAttributedString(self as CFAttributedString)
        let frameRef = CTFramesetterCreateFrame(frameSetterRef, CFRange(location: 0, length: 0), path.cgPath, nil)
        let lines = CTFrameGetLines(frameRef) as [AnyObject]
        return lines as? [CTLine]
    }

    func attributedString(for line: CTLine) -> NSAttributedString {
        let range = CTLineGetStringRange(line)
        return attributedSubstring(from: NSRange(location: range.location, length: range.length))
    }

    func appendingString(_ appendingString: NSAttributedString) -> NSAttributedString {
        let mutableString = NSMutableAttributedString(attributedString: self)
        mutableString.append(appendingString)
        return mutableString
    }
}
