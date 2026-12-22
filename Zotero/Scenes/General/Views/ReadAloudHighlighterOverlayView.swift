//
//  ReadAloudHighlighterOverlayView.swift
//  Zotero
//
//  Created by Michal Rentka on 09.03.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

final class ReadAloudHighlighterOverlayView: UIView {
    static let topSpacing: CGFloat = 20

    private weak var effectView: UIVisualEffectView?
    private weak var textLabel: UILabel?
    private weak var textContainer: UIView?
    private weak var colorButton: UIButton?
    private(set) var selectedAnnotationTool: AnnotationTool
    private(set) var selectedColor: String

    var deleteAction: (() -> Void)?
    var skipBackwardAction: (() -> Void)?
    var backwardAction: (() -> Void)?
    var forwardAction: (() -> Void)?
    var skipForwardAction: (() -> Void)?
    var annotationToolChanged: ((AnnotationTool) -> Void)?
    var annotationColorChanged: ((String) -> Void)?
    var onMenuPresented: (() -> Void)?
    var onMenuDismissed: (() -> Void)?
    var currentText: String? { textLabel?.text }

    init(isCompact: Bool, annotationTool: AnnotationTool, annotationColor: String) {
        selectedAnnotationTool = annotationTool
        selectedColor = annotationColor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setup(isCompact: isCompact)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(text: String?) {
        textLabel?.text = text
        updateTextPreviewAppearance()
    }

    func setContentVisible(_ visible: Bool) {
        if #available(iOS 26.0, *), let effectView {
            ReaderControlStyle.set(glass: effectView, visible: visible)
        } else {
            alpha = visible ? 1 : 0
        }
    }

    // MARK: - Programmatic Updates

    func selectAnnotationTool(_ tool: AnnotationTool) {
        guard tool != selectedAnnotationTool else { return }
        applyAnnotationTool(tool)
    }

    func selectColor(at index: Int) {
        let colors = availableColors
        guard index >= 0, index < colors.count else { return }
        let hex = colors[index]
        guard hex != selectedColor else { return }
        applyColor(hex)
    }

    // MARK: - Setup

    private func setup(isCompact: Bool) {
        let contentView: UIView
        let separatorInset: CGFloat
        if #available(iOS 26.0, *) {
            let effectView = ReaderControlStyle.makeGlass(corners: .corners(radius: .fixed(16)))
            addSubview(effectView)
            NSLayoutConstraint.activate([
                effectView.topAnchor.constraint(equalTo: topAnchor),
                effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
                trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
                bottomAnchor.constraint(equalTo: effectView.bottomAnchor)
            ])
            self.effectView = effectView
            contentView = effectView.contentView
            separatorInset = 16
        } else {
            backgroundColor = .systemBackground
            layer.cornerRadius = 13
            layer.masksToBounds = true
            layer.borderWidth = 1 / UIScreen.main.scale
            layer.borderColor = UIColor.separator.cgColor
            contentView = self
            separatorInset = 0
        }

        let textLabel = createTextLabel()
        let textContainer = createTextContainer(textLabel: textLabel)
        let separator = createSeparator()
        let buttonStack = createButtonStack()

        contentView.addSubview(textContainer)
        contentView.addSubview(separator)
        contentView.addSubview(buttonStack)

        if isCompact {
            // Compact: text on top, controls on bottom
            NSLayoutConstraint.activate([
                textContainer.topAnchor.constraint(equalTo: topAnchor, constant: 12),
                textContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                trailingAnchor.constraint(equalTo: textContainer.trailingAnchor, constant: 12),
                separator.topAnchor.constraint(equalTo: textContainer.bottomAnchor, constant: 12),
                separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: separatorInset),
                trailingAnchor.constraint(equalTo: separator.trailingAnchor, constant: separatorInset),
                separator.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
                buttonStack.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4),
                buttonStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                trailingAnchor.constraint(equalTo: buttonStack.trailingAnchor, constant: 8),
                bottomAnchor.constraint(equalTo: buttonStack.bottomAnchor, constant: 4)
            ])
        } else {
            // Regular: controls on top, text on bottom
            NSLayoutConstraint.activate([
                buttonStack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
                buttonStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                trailingAnchor.constraint(equalTo: buttonStack.trailingAnchor, constant: 8),
                separator.topAnchor.constraint(equalTo: buttonStack.bottomAnchor, constant: 4),
                separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: separatorInset),
                trailingAnchor.constraint(equalTo: separator.trailingAnchor, constant: separatorInset),
                separator.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
                textContainer.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 12),
                textContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                trailingAnchor.constraint(equalTo: textContainer.trailingAnchor, constant: 12),
                bottomAnchor.constraint(equalTo: textContainer.bottomAnchor, constant: 12)
            ])
        }

        self.textLabel = textLabel
        self.textContainer = textContainer
        updateTextPreviewAppearance()
    }

    private func createTextLabel() -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .label
        return label
    }

    private func createTextContainer(textLabel: UILabel) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.layer.cornerRadius = 4
        container.addSubview(textLabel)
        NSLayoutConstraint.activate([
            textLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            textLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            container.trailingAnchor.constraint(equalTo: textLabel.trailingAnchor, constant: 8),
            container.bottomAnchor.constraint(equalTo: textLabel.bottomAnchor, constant: 8)
        ])
        return container
    }

    private func createSeparator() -> UIView {
        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = .separator
        return separator
    }

    private func createButtonStack() -> UIStackView {
        let imageConfig = UIImage.SymbolConfiguration(scale: .large)

        let deleteButton = createButton(systemName: "trash", label: L10n.delete, config: imageConfig, tintColor: .systemRed) { [weak self] in self?.deleteAction?() }
        let skipBackwardButton = createButton(systemName: "arrow.left.to.line", label: L10n.Accessibility.Speech.extendHighlightBackward, config: imageConfig) { [weak self] in self?.skipBackwardAction?() }
        let backwardButton = createButton(systemName: "arrow.left", label: L10n.Accessibility.Speech.moveHighlightBackward, config: imageConfig) { [weak self] in self?.backwardAction?() }
        let forwardButton = createButton(systemName: "arrow.right", label: L10n.Accessibility.Speech.moveHighlightForward, config: imageConfig) { [weak self] in self?.forwardAction?() }
        let skipForwardButton = createButton(systemName: "arrow.right.to.line", label: L10n.Accessibility.Speech.extendHighlightForward, config: imageConfig) { [weak self] in self?.skipForwardAction?() }
        let colorButton = createColorButton()

        let stack = UIStackView(arrangedSubviews: [deleteButton, skipBackwardButton, backwardButton, forwardButton, skipForwardButton, colorButton])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.distribution = .equalSpacing
        if #available(iOS 26.0, *) {
            stack.maximumContentSizeCategory = .extraExtraExtraLarge
            stack.addInteraction(UILargeContentViewerInteraction())
            // In narrow documents all buttons shrink equally.
            let buttonWidth = deleteButton.widthAnchor.constraint(equalToConstant: 36)
            buttonWidth.priority = .defaultHigh
            NSLayoutConstraint.activate([buttonWidth] + stack.arrangedSubviews.dropFirst().map({ $0.widthAnchor.constraint(equalTo: deleteButton.widthAnchor) }))
            for button in stack.arrangedSubviews.compactMap({ $0 as? UIButton }) {
                button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                button.configuration?.contentInsets.leading = 0
                button.configuration?.contentInsets.trailing = 0
                button.pointerStyleProvider = ReaderControlStyle.pointerStyleProvider(circular: true)
                button.showsLargeContentViewer = true
                button.largeContentTitle = button.accessibilityLabel
            }
        }
        return stack
    }

    private func createButton(
        systemName: String,
        label: String,
        config: UIImage.SymbolConfiguration,
        tintColor: UIColor? = nil,
        action: @escaping () -> Void
    ) -> UIButton {
        var buttonConfig = UIButton.Configuration.plain()
        buttonConfig.image = UIImage(systemName: systemName, withConfiguration: config)
        if let tintColor {
            buttonConfig.baseForegroundColor = tintColor
        } else if #available(iOS 26.0, *) {
            buttonConfig.baseForegroundColor = .label
        } else {
            buttonConfig.baseForegroundColor = Asset.Colors.zoteroBlueWithDarkMode.color
        }
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        let button = UIButton(configuration: buttonConfig)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = label
        button.addAction(UIAction(handler: { _ in action() }), for: .touchUpInside)
        return button
    }

    private func createColorButton() -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = selectedAnnotationTool.image.withRenderingMode(.alwaysTemplate)
        config.baseForegroundColor = UIColor(hex: selectedColor)
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        let button = MenuTrackingButton(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = L10n.Accessibility.Speech.annotationStyle
        button.accessibilityValue = annotationStyleDescription
        button.menu = buildMenu()
        button.showsMenuAsPrimaryAction = true
        button.menuWillPresent = { [weak self] in self?.onMenuPresented?() }
        button.menuDidDismiss = { [weak self] in self?.onMenuDismissed?() }
        colorButton = button
        return button
    }

    // MARK: - Menu

    private func buildMenu() -> UIMenu {
        let toolActions: [UIAction] = [AnnotationTool.highlight, .underline].map { tool in
            UIAction(
                title: tool.name,
                image: tool.image.withRenderingMode(.alwaysTemplate),
                state: tool == selectedAnnotationTool ? .on : .off
            ) { [weak self] _ in
                self?.applyAnnotationTool(tool)
            }
        }
        let toolSection = UIMenu(title: "", options: .displayInline, children: toolActions)

        let colorActions: [UIAction] = availableColors.map { hex in
            UIAction(
                title: AnnotationsConfig.colorNames[hex] ?? hex,
                image: colorSwatchImage(for: hex),
                state: hex == selectedColor ? .on : .off
            ) { [weak self] _ in
                self?.applyColor(hex)
            }
        }
        let colorSection = UIMenu(title: "", options: .displayInline, children: colorActions)

        return UIMenu(children: [toolSection, colorSection])
    }

    // MARK: - Shared State Updates

    private var availableColors: [String] {
        AnnotationsConfig.colors(for: selectedAnnotationTool == .highlight ? .highlight : .underline)
    }

    private func applyAnnotationTool(_ tool: AnnotationTool) {
        selectedAnnotationTool = tool
        updateColorButtonAppearance()
        updateTextPreviewAppearance()
        colorButton?.menu = buildMenu()
        annotationToolChanged?(tool)
    }

    private func applyColor(_ hex: String) {
        selectedColor = hex
        updateColorButtonAppearance()
        updateTextPreviewAppearance()
        colorButton?.menu = buildMenu()
        annotationColorChanged?(hex)
    }

    // MARK: - Appearance

    private func updateTextPreviewAppearance() {
        guard let text = textLabel?.text ?? textLabel?.attributedText?.string else { return }
        let color = UIColor(hex: selectedColor)
        switch selectedAnnotationTool {
        case .highlight:
            textContainer?.backgroundColor = color.withAlphaComponent(0.4)
            textLabel?.attributedText = nil
            textLabel?.text = text

        case .underline:
            textContainer?.backgroundColor = .clear
            textLabel?.attributedText = NSAttributedString(
                string: text,
                attributes: [
                    .underlineStyle: NSUnderlineStyle.thick.rawValue,
                    .underlineColor: color,
                    .font: UIFont.preferredFont(forTextStyle: .body),
                    // Glass redraws text in the system label color, which also discards the underline color.
                    .foregroundColor: UIColor { UIColor.label.resolvedColor(with: $0) }
                ]
            )

        default:
            break
        }
    }

    private func updateColorButtonAppearance() {
        var config = colorButton?.configuration ?? UIButton.Configuration.plain()
        config.image = selectedAnnotationTool.image.withRenderingMode(.alwaysTemplate)
        config.baseForegroundColor = UIColor(hex: selectedColor)
        colorButton?.configuration = config
        colorButton?.accessibilityValue = annotationStyleDescription
    }

    private var annotationStyleDescription: String {
        return [selectedAnnotationTool.name, AnnotationsConfig.colorNames[selectedColor]].compactMap({ $0 }).joined(separator: ", ")
    }

    private func colorSwatchImage(for hex: String) -> UIImage {
        let size = CGSize(width: 20, height: 20)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            UIColor(hex: hex).setFill()
            let rect = CGRect(origin: .zero, size: size)
            UIBezierPath(roundedRect: rect, cornerRadius: 4).fill()
        }
    }
}
