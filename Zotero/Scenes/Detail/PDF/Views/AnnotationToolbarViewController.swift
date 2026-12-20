//
//  AnnotationToolbarViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 31.10.2022.
//  Copyright © 2022 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

struct AnnotationToolOptions: OptionSet {
    typealias RawValue = Int8

    let rawValue: Int8

    static let stylus = AnnotationToolOptions(rawValue: 1 << 0)
}

protocol AnnotationToolbarLeadingView: UIView {
    var playbackButtons: [UIButton] { get }

    func update(toRotation rotation: AnnotationToolbarViewController.Rotation)
}

protocol AnnotationToolbarDelegate: AnyObject {
    var canUndo: Bool { get }
    var canRedo: Bool { get }

    func toggle(tool: AnnotationTool, options: AnnotationToolOptions)
    func showToolOptions(sourceItem: UIPopoverPresentationControllerSourceItem)
    func closeAnnotationToolbar()
    func performUndo()
    func performRedo()
}

class AnnotationToolbarViewController: UIViewController {
    enum Rotation {
        case horizontal, vertical
    }

    // MARK: - Public

    weak var delegate: AnnotationToolbarDelegate?
    var availableHeight: CGFloat = 0 {
        didSet {
            if availableHeight != oldValue {
                sizeDidChange()
            }
        }
    }

    var availableWidth: CGFloat {
        return view.bounds.width - view.safeAreaInsets.left - view.safeAreaInsets.right
    }

    func regularVerticalLength(includingPlayback: Bool) -> CGFloat {
        return AnnotationToolbarLayout.vertical.requiredLength(
            toolCount: tools.count, undoRedo: undoRedoEnabled, playback: includingPlayback && leadingView != nil, picker: selectedIndex != nil, compact: false
        )
    }

    func fittedVerticalLength(availableHeight: CGFloat, includingPlayback: Bool) -> CGFloat {
        return AnnotationToolbarLayout.vertical.fittedLength(
            availableLength: availableHeight, toolCount: tools.count, selectedIndex: selectedIndex, undoRedo: undoRedoEnabled, playback: includingPlayback && leadingView != nil
        )
    }

    func isOverDragHandle(_ point: CGPoint) -> Bool {
        let frame = dragHandle.convert(dragHandle.bounds, to: view)
        switch rotation {
        case .horizontal:
            return point.x >= frame.minX

        case .vertical:
            return point.y >= frame.minY
        }
    }

    var toolOptionsButton: UIButton? {
        guard selectedIndex != nil else { return nil }
        return colorPickerButton.isHidden ? moreButton : colorPickerButton
    }

    // MARK: - Private state

    private let undoRedoEnabled: Bool
    private let disposeBag: DisposeBag
    private let tools: [AnnotationTool]
    private var rotation: Rotation = .horizontal
    private var selectedIndex: Int?
    private var lastLength: CGFloat?
    private var currentFit: AnnotationToolbarLayout.Fit?
    private var lastGestureRecognizerTouch: UITouch?

    private var layout: AnnotationToolbarLayout {
        return rotation == .horizontal ? .horizontal : .vertical
    }

    // MARK: - Subviews

    private weak var colorPickerButton: UIButton!
    private weak var moreButton: UIButton!
    private weak var undoButton: UIButton?
    private weak var redoButton: UIButton?
    private weak var dragHandle: UIImageView!
    private weak var effectView: UIVisualEffectView?
    private var contentView: UIView { effectView?.contentView ?? view }
    private weak var leadingView: AnnotationToolbarLeadingView?
    private weak var toolsStackView: UIStackView!
    private weak var additionalStackView: UIStackView!
    private weak var hairlineView: UIView?

    // MARK: - Constraints

    private var layoutConstraints: [NSLayoutConstraint] = []
    private weak var toolsStartConstraint: NSLayoutConstraint?
    private weak var toolsCenterConstraint: NSLayoutConstraint?
    private weak var pickerToToolsGapConstraint: NSLayoutConstraint?
    private weak var toolsToAdditionalSeparatorConstraint: NSLayoutConstraint?

    // MARK: - Init

    init(tools: [AnnotationTool], undoRedoEnabled: Bool) {
        self.tools = tools
        self.undoRedoEnabled = undoRedoEnabled
        self.disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - View lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        view.addInteraction(UILargeContentViewerInteraction())
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentHuggingPriority(.required, for: .vertical)

        setupSubviews()
        applyLayout()

        func setupSubviews() {
            if #available(iOS 26.0, *) {
                let effectView = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
                effectView.cornerConfiguration = .capsule()
                effectView.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(effectView)
                NSLayoutConstraint.activate([
                    effectView.topAnchor.constraint(equalTo: view.topAnchor),
                    effectView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                    effectView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    effectView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
                ])
                self.effectView = effectView
            }

            let tools = makeToolsStackView()
            contentView.addSubview(tools)
            toolsStackView = tools

            let picker = makeColorPickerButton()
            contentView.addSubview(picker)
            colorPickerButton = picker

            let additional = makeAdditionalStackView()
            contentView.addSubview(additional)
            additionalStackView = additional

            if #available(iOS 26.0, *) {
                picker.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 21, weight: .regular, scale: .large)
                tools.tintColor = .label
                additional.tintColor = .label
            } else {
                view.backgroundColor = Asset.Colors.navbarBackground.color
                tools.tintColor = Asset.Colors.zoteroBlue.color
                additional.tintColor = Asset.Colors.zoteroBlue.color
                setupHairline()
            }

            func setupHairline() {
                let hairline = UIView()
                hairline.translatesAutoresizingMaskIntoConstraints = false
                hairline.backgroundColor = .separator
                view.addSubview(hairline)
                hairlineView = hairline

                NSLayoutConstraint.activate([
                    hairline.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
                    hairline.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    hairline.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    hairline.bottomAnchor.constraint(equalTo: view.bottomAnchor)
                ])
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        sizeDidChange()
    }

    // MARK: - Public API

    /// Animate the glass material itself. Fading its ancestor interferes with backdrop rendering.
    func setContentVisible(_ visible: Bool) {
        if #available(iOS 26.0, *), let effectView {
            effectView.contentView.alpha = visible ? 1 : 0
            if visible != (effectView.effect != nil) {
                effectView.effect = visible ? UIGlassEffect(style: .regular) : nil
            }
        } else {
            view.alpha = visible ? 1 : 0
        }
    }

    func didChange(undoState undoEnabled: Bool, redoState redoEnabled: Bool) {
        undoButton?.isEnabled = undoEnabled
        redoButton?.isEnabled = redoEnabled
    }

    func set(activeColor: UIColor) {
        // Glass adapts the default button tint for contrast. The swatch must keep the annotation color.
        colorPickerButton.configuration?.baseForegroundColor = activeColor
    }

    func set(selected: Bool, to tool: AnnotationTool, color: UIColor?) {
        guard let idx = tools.firstIndex(of: tool) else { return }
        (toolsStackView.arrangedSubviews[idx] as? CheckboxButton)?.isSelected = selected
        selectedIndex = selected ? idx : nil
        lastLength = nil
        sizeDidChange()

        if selected {
            set(activeColor: color ?? Asset.Colors.zoteroBlue.color)

            let imageName: String
            switch tool {
            case .ink, .image, .highlight, .note, .freeText, .underline:
                imageName = "circle.fill"

            default:
                imageName = "circle"
            }

            colorPickerButton.setImage(UIImage(systemName: imageName, withConfiguration: UIImage.SymbolConfiguration(scale: .large)), for: .normal)
        }
    }

    func set(rotation: Rotation) {
        // Only rebuild constraints when the rotation actually changes. The handler calls this on every
        // interface-visibility change (which doesn't affect rotation), and tearing down + reactivating
        // the whole constraint set mid-animation leaves UIStackView with stale layout state.
        guard self.rotation != rotation else { return }
        self.rotation = rotation
        applyLayout()
    }

    func setLeadingView(view: AnnotationToolbarLeadingView?) {
        if let oldView = leadingView {
            oldView.removeFromSuperview()
            leadingView = nil
        }
        if let view {
            contentView.addSubview(view)
            self.leadingView = view
        }
        applyLayout()
    }

    func prepareForSizeChange() {
        lastLength = nil
        applyFit(availableLength: layout.minimumLength)
    }

    func sizeDidChange() {
        let length = rotation == .horizontal ? availableWidth : availableHeight
        guard length != lastLength else { return }
        lastLength = length
        applyFit(availableLength: length)
    }

    private func applyFit(availableLength: CGFloat) {
        let fit = layout.fit(
            availableLength: availableLength, toolCount: tools.count, selectedIndex: selectedIndex, undoRedo: undoRedoEnabled, playback: leadingView != nil
        )
        guard fit != currentFit else { return }
        currentFit = fit

        let spacing = layout.buttonSpacing(isCompact: fit.isCompact)
        toolsStackView.spacing = spacing
        additionalStackView.spacing = spacing

        let showPlayback = leadingView != nil && !fit.playbackInMenu
        toolsStartConstraint?.constant = layout.toolsStart(playback: showPlayback)
        toolsCenterConstraint?.isActive = showPlayback
        let pickerGap = layout.pickerToToolsGap(isCompact: fit.isCompact)
        let pickerLength = fit.picker == .button ? layout.buttonSize + pickerGap : 0
        pickerToToolsGapConstraint?.constant = pickerGap
        toolsToAdditionalSeparatorConstraint?.constant = layout.toolsToAdditionalGap(isCompact: fit.isCompact) + pickerLength

        for (index, button) in toolsStackView.arrangedSubviews.enumerated() {
            setVisible(button === moreButton ? fit.showsMore : fit.visibleTools.contains(index), for: button)
        }
        setVisible(fit.picker == .button, for: colorPickerButton)
        setVisible(showPlayback, for: leadingView)
        setVisible(!fit.undoRedoInMenu, for: undoButton)
        setVisible(!fit.undoRedoInMenu, for: redoButton)
        toolsStackView.invalidateIntrinsicContentSize()
        additionalStackView.invalidateIntrinsicContentSize()
        view.setNeedsLayout()
        if rotation == .vertical {
            // The stacks can resize during the reader's layout pass while the capsule keeps its old height.
            view.superview?.setNeedsLayout()
        }

        func setVisible(_ visible: Bool, for item: UIView?) {
            // Repeated assignments to isHidden can leave arranged subviews at stale frames.
            guard let item, item.isHidden == visible else { return }
            item.isHidden = !visible
        }
    }

    // MARK: - Layout

    private func applyLayout() {
        if #unavailable(iOS 26.0) {
            view.layer.cornerRadius = rotation == .vertical ? 8 : 0
            hairlineView?.isHidden = rotation == .vertical
        }

        let stackAxis: NSLayoutConstraint.Axis = (rotation == .horizontal) ? .horizontal : .vertical
        toolsStackView.axis = stackAxis
        additionalStackView.axis = stackAxis

        NSLayoutConstraint.deactivate(layoutConstraints)
        layoutConstraints.removeAll(keepingCapacity: true)

        switch rotation {
        case .horizontal:
            layoutConstraints.append(view.heightAnchor.constraint(equalToConstant: layout.thickness))
            buildHorizontalConstraints()

        case .vertical:
            layoutConstraints.append(view.widthAnchor.constraint(equalToConstant: layout.thickness))
            buildVerticalConstraints()
        }

        leadingView?.update(toRotation: rotation)

        NSLayoutConstraint.activate(layoutConstraints)
        currentFit = nil
        prepareForSizeChange()
        view.setNeedsLayout()
    }

    private func buildHorizontalConstraints() {
        let cross = layout.crossAxisInset
        let pickerGap = colorPickerButton.leadingAnchor.constraint(equalTo: toolsStackView.trailingAnchor)
        let separator = additionalStackView.leadingAnchor.constraint(greaterThanOrEqualTo: toolsStackView.trailingAnchor)
        // The window margins can change before the next layout pass updates the overflow menu.
        separator.priority = .defaultHigh
        pickerToToolsGapConstraint = pickerGap
        toolsToAdditionalSeparatorConstraint = separator

        layoutConstraints.append(contentsOf: [
            // Vertically center all main items between top/bottom inset.
            toolsStackView.topAnchor.constraint(equalTo: view.topAnchor, constant: cross),
            view.bottomAnchor.constraint(equalTo: toolsStackView.bottomAnchor, constant: cross),
            colorPickerButton.topAnchor.constraint(equalTo: view.topAnchor, constant: cross),
            view.bottomAnchor.constraint(equalTo: colorPickerButton.bottomAnchor, constant: cross),
            additionalStackView.topAnchor.constraint(equalTo: view.topAnchor, constant: cross),
            view.bottomAnchor.constraint(equalTo: additionalStackView.bottomAnchor, constant: cross),
            pickerGap,
            separator,
            view.safeAreaLayoutGuide.trailingAnchor.constraint(equalTo: additionalStackView.trailingAnchor, constant: layout.additionalInset)
        ])

        let start = toolsStackView.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor)
        let preferredStart = toolsStackView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: layout.toolsInset)
        preferredStart.priority = .defaultLow
        toolsStartConstraint = start
        layoutConstraints.append(contentsOf: [start, preferredStart])
        if let leadingView {
            // Prefer centered tools during playback, allowing them to shift when space is tight.
            let center = toolsStackView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor)
            center.priority = UILayoutPriority(500)
            toolsCenterConstraint = center
            layoutConstraints.append(contentsOf: [
                leadingView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: layout.leadingViewInset),
                leadingView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                center
            ])
        }
    }

    private func buildVerticalConstraints() {
        let cross = layout.crossAxisInset
        let pickerGap = colorPickerButton.topAnchor.constraint(equalTo: toolsStackView.bottomAnchor)
        // An exact gap lets the vertical toolbar shrink when tools move into More.
        let separator = additionalStackView.topAnchor.constraint(equalTo: toolsStackView.bottomAnchor)
        pickerToToolsGapConstraint = pickerGap
        toolsToAdditionalSeparatorConstraint = separator

        layoutConstraints.append(contentsOf: [
            // Horizontally center all main items between left/right inset.
            toolsStackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: cross),
            view.trailingAnchor.constraint(equalTo: toolsStackView.trailingAnchor, constant: cross),
            colorPickerButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: cross),
            view.trailingAnchor.constraint(equalTo: colorPickerButton.trailingAnchor, constant: cross),
            additionalStackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: cross),
            view.trailingAnchor.constraint(equalTo: additionalStackView.trailingAnchor, constant: cross),
            pickerGap,
            separator,
            view.bottomAnchor.constraint(equalTo: additionalStackView.bottomAnchor, constant: layout.additionalInset)
        ])

        let start = toolsStackView.topAnchor.constraint(equalTo: view.topAnchor)
        toolsStartConstraint = start
        layoutConstraints.append(start)
        if let leadingView {
            layoutConstraints.append(contentsOf: [
                leadingView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                leadingView.topAnchor.constraint(equalTo: view.topAnchor, constant: layout.leadingViewInset)
            ])
        }
    }

    // MARK: - Setup

    private func makeToolsStackView() -> UIStackView {
        let buttons: [UIView] = tools.map(makeToolButton(for:)) + [makeMoreButton()]
        let stack = UIStackView(arrangedSubviews: buttons)
        stack.showsLargeContentViewer = true
        stack.axis = .horizontal
        stack.spacing = 0
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        stack.setContentHuggingPriority(.required, for: .horizontal)
        stack.setContentHuggingPriority(.required, for: .vertical)
        return stack
    }

    private func makeToolButton(for tool: AnnotationTool) -> CheckboxButton {
        let button = CheckboxButton(image: tool.image.withRenderingMode(.alwaysTemplate), contentInsets: layout.buttonContentInsets)
        if #available(iOS 26.0, *) {
            button.deselectedTintColor = .label
            button.configuration?.cornerStyle = .capsule
        }
        button.pointerStyleProvider = AnnotationToolbarLayout.pointerStyleProvider()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.showsLargeContentViewer = true
        button.accessibilityLabel = tool.accessibilityLabel
        button.largeContentTitle = tool.name
        button.setContentCompressionResistancePriority(.required, for: .vertical)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.isHidden = true
        button.widthAnchor.constraint(equalTo: button.heightAnchor).isActive = true
        button.setNeedsUpdateConfiguration()

        let recognizer = UITapGestureRecognizer()
        recognizer.delegate = self
        recognizer.rx.event
            .subscribe(onNext: { [weak self] _ in
                guard let self else { return }
                delegate?.toggle(tool: tool, options: currentAnnotationOptions)
            })
            .disposed(by: disposeBag)
        button.addGestureRecognizer(recognizer)

        return button
    }

    private func makeMoreButton() -> UIButton {
        var config = UIButton.Configuration.plain()
        config.contentInsets = layout.buttonContentInsets
        config.image = UIImage(systemName: "ellipsis")?.withRenderingMode(.alwaysTemplate)
        let button = UIButton(type: .custom)
        button.configuration = config
        button.pointerStyleProvider = AnnotationToolbarLayout.pointerStyleProvider()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.showsLargeContentViewer = true
        button.accessibilityLabel = L10n.Accessibility.Pdf.showMoreTools
        button.largeContentTitle = L10n.Accessibility.Pdf.showMoreTools
        button.setContentCompressionResistancePriority(.required, for: .vertical)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        moreButton = button
        button.showsMenuAsPrimaryAction = true
        // Playback and undo state can change without a layout pass.
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.overflowItems() ?? [])
        }])
        button.widthAnchor.constraint(equalTo: button.heightAnchor).isActive = true
        return button
    }

    private func makeColorPickerButton() -> UIButton {
        var config = UIButton.Configuration.plain()
        config.contentInsets = layout.buttonContentInsets
        config.image = UIImage(systemName: "circle.fill")?.applyingSymbolConfiguration(.init(scale: .large))
        let button = UIButton()
        button.configuration = config
        button.pointerStyleProvider = AnnotationToolbarLayout.pointerStyleProvider(circular: true)
        button.showsLargeContentViewer = true
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .vertical)
        button.widthAnchor.constraint(equalTo: button.heightAnchor).isActive = true
        button.isHidden = true
        button.accessibilityLabel = L10n.Accessibility.Pdf.colorPicker
        button.largeContentTitle = L10n.Accessibility.Pdf.colorPicker
        button.rx.controlEvent(.touchUpInside)
            .subscribe(onNext: { [weak self] _ in
                guard let self else { return }
                delegate?.showToolOptions(sourceItem: colorPickerButton)
            })
            .disposed(by: disposeBag)
        return button
    }

    private func makeAdditionalStackView() -> UIStackView {
        let stack = UIStackView(arrangedSubviews: createAdditionalItems())
        stack.showsLargeContentViewer = true
        stack.axis = .horizontal
        stack.spacing = 0
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.setContentCompressionResistancePriority(.required, for: .vertical)
        stack.setContentHuggingPriority(.required, for: .horizontal)
        stack.setContentHuggingPriority(.required, for: .vertical)
        return stack
    }

    private func createAdditionalItems() -> [UIView] {
        var items: [UIView] = []

        if undoRedoEnabled {
            var undoConfig = UIButton.Configuration.plain()
            undoConfig.contentInsets = layout.buttonContentInsets
            undoConfig.image = UIImage(systemName: "arrow.uturn.left")?.applyingSymbolConfiguration(.init(scale: .large))
            let undo = UIButton(type: .custom)
            undo.configuration = undoConfig
            undo.isEnabled = delegate?.canUndo ?? false
            undo.showsLargeContentViewer = true
            undo.accessibilityLabel = L10n.Accessibility.Pdf.undo
            undo.largeContentTitle = L10n.Accessibility.Pdf.undo
            undo.rx.controlEvent(.touchUpInside)
                .subscribe(onNext: { [weak self] _ in
                    guard let self, delegate?.canUndo == true else { return }
                    delegate?.performUndo()
                })
                .disposed(by: disposeBag)
            undoButton = undo
            items.append(undo)

            var redoConfig = UIButton.Configuration.plain()
            redoConfig.contentInsets = layout.buttonContentInsets
            redoConfig.image = UIImage(systemName: "arrow.uturn.right")?.applyingSymbolConfiguration(.init(scale: .large))
            let redo = UIButton(type: .custom)
            redo.configuration = redoConfig
            redo.isEnabled = delegate?.canRedo ?? false
            redo.showsLargeContentViewer = true
            redo.accessibilityLabel = L10n.Accessibility.Pdf.redo
            redo.largeContentTitle = L10n.Accessibility.Pdf.redo
            redo.rx.controlEvent(.touchUpInside)
                .subscribe(onNext: { [weak self] _ in
                    guard let self, delegate?.canRedo == true else { return }
                    delegate?.performRedo()
                })
                .disposed(by: disposeBag)
            redoButton = redo
            items.append(redo)
        }

        var closeConfig = UIButton.Configuration.plain()
        closeConfig.contentInsets = layout.buttonContentInsets
        closeConfig.image = UIImage(systemName: "xmark.circle")?.applyingSymbolConfiguration(.init(scale: .large))
        let close = UIButton(type: .custom)
        close.configuration = closeConfig
        close.showsLargeContentViewer = true
        close.accessibilityLabel = L10n.close
        close.largeContentTitle = L10n.close
        close.rx.controlEvent(.touchUpInside)
            .subscribe(onNext: { [weak self] _ in
                self?.delegate?.closeAnnotationToolbar()
            })
            .disposed(by: disposeBag)
        items.append(close)

        let handle = UIImageView(image: UIImage(systemName: "line.3.horizontal")?.applyingSymbolConfiguration(.init(scale: .large)))
        handle.showsLargeContentViewer = false
        handle.contentMode = .center
        items.append(handle)
        dragHandle = handle

        for view in items {
            (view as? UIButton)?.pointerStyleProvider = AnnotationToolbarLayout.pointerStyleProvider(circular: view === close)
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .vertical)
            view.widthAnchor.constraint(equalTo: view.heightAnchor).isActive = true
        }

        return items
    }

    // MARK: - Helpers

    private var currentAnnotationOptions: AnnotationToolOptions {
        if lastGestureRecognizerTouch?.type == .stylus {
            return .stylus
        }
        return []
    }

    private func overflowItems() -> [UIMenuElement] {
        guard let fit = currentFit else { return [] }
        var items: [UIMenuElement] = []
        if fit.picker == .menu {
            items.append(UIAction(title: L10n.Accessibility.Pdf.colorPicker, image: colorPickerButton.currentImage) { [weak self] _ in
                guard let self else { return }
                delegate?.showToolOptions(sourceItem: moreButton)
            })
        }
        for (index, tool) in tools.enumerated() where !fit.visibleTools.contains(index) {
            items.append(UIAction(
                title: tool.name,
                image: tool.image.withRenderingMode(.alwaysTemplate),
                discoverabilityTitle: tool.accessibilityLabel,
                state: selectedIndex == index ? .on : .off,
                handler: { [weak self] _ in
                    guard let self else { return }
                    delegate?.toggle(tool: tool, options: currentAnnotationOptions)
                }
            ))
        }
        if fit.undoRedoInMenu, let undoButton, let redoButton {
            items.append(actionGroup(for: [undoButton, redoButton]))
        }
        if fit.playbackInMenu, let leadingView {
            items.append(actionGroup(for: leadingView.playbackButtons))
        }
        return items

        func actionGroup(for buttons: [UIButton]) -> UIMenu {
            let actions = buttons.map { button in
                return UIAction(title: button.accessibilityLabel ?? "", image: button.currentImage, attributes: button.isEnabled ? [] : .disabled) { [weak button] _ in
                    button?.sendActions(for: .touchUpInside)
                }
            }
            return UIMenu(options: .displayInline, children: actions)
        }
    }
}

extension AnnotationToolbarViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        lastGestureRecognizerTouch = touch
        return true
    }
}
