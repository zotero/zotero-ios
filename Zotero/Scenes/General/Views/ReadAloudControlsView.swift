//
//  ReadAloudControlsView.swift
//  Zotero
//
//  Created by Michal Rentka on 01.07.2025.
//  Copyright © 2025 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

final class ReadAloudControlsView<Delegate: SpeechManagerDelegate>: UIView, AnnotationToolbarLeadingView {
    enum Kind {
        case annotationToolbar, bottomToolbar, navbar
    }

    let type: Kind
    unowned let controlsView: ReadAloudControlsStackView<Delegate>

    private weak var widthConstraint: NSLayoutConstraint?
    private weak var heightConstraint: NSLayoutConstraint?
    private weak var settingsButton: UIButton?
    private weak var remainingTimeButton: UIButton?
    private let disposeBag = DisposeBag()

    init(type: Kind, speechManager: SpeechManager<Delegate>, playAction: @escaping () -> Void, settingsMenu: UIMenu, highlighterAction: (() -> Void)? = nil) {
        let controls = ReadAloudControlsStackView(speechManager: speechManager, playAction: playAction)
        self.type = type
        controlsView = controls
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false
        layer.masksToBounds = false

        switch type {
        case .annotationToolbar:
            setupAnnotationToolbar(controls: controls)

        case .navbar:
            setupNavbar(controls: controls, speechManager: speechManager, highlighterAction: highlighterAction)

        case .bottomToolbar:
            setupBottomToolbar(controls: controls, speechManager: speechManager, settingsMenu: settingsMenu, highlighterAction: highlighterAction)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var playbackButtons: [UIButton] {
        return controlsView.arrangedSubviews.compactMap({ $0 as? UIButton }).filter({ !$0.isHidden })
    }

    func update(toRotation rotation: AnnotationToolbarViewController.Rotation) {
        switch rotation {
        case .horizontal:
            widthConstraint?.constant = AnnotationToolbarLayout.playbackLength
            heightConstraint?.constant = 44
            controlsView.axis = .horizontal

        case .vertical:
            widthConstraint?.constant = 44
            heightConstraint?.constant = AnnotationToolbarLayout.playbackLength
            controlsView.axis = .vertical
        }
    }

    // MARK: - Setup

    private func setupAnnotationToolbar(controls: ReadAloudControlsStackView<Delegate>) {
        if #available(iOS 26.0, *) {
            tintColor = .label
        } else {
            backgroundColor = .systemGray6
        }
        setupPlaybackPointers(controls: controls)
        addSubview(controls)
        let height = controls.heightAnchor.constraint(equalToConstant: 44)
        let width = widthAnchor.constraint(equalToConstant: AnnotationToolbarLayout.playbackLength)
        NSLayoutConstraint.activate([
            height,
            width,
            controls.topAnchor.constraint(equalTo: topAnchor),
            controls.leadingAnchor.constraint(equalTo: leadingAnchor),
            trailingAnchor.constraint(equalTo: controls.trailingAnchor),
            bottomAnchor.constraint(equalTo: controls.bottomAnchor)
        ])
        layer.cornerRadius = 22
        heightConstraint = height
        widthConstraint = width
    }

    private func setupPlaybackPointers(controls: ReadAloudControlsStackView<Delegate>) {
        for case let button as UIButton in controls.arrangedSubviews {
            let circular = button === controls.backwardButton || button === controls.forwardButton
            button.pointerStyleProvider = ReaderControlStyle.pointerStyleProvider(circular: circular)
        }
    }

    private func setupNavbar(controls: ReadAloudControlsStackView<Delegate>, speechManager: SpeechManager<Delegate>, highlighterAction: (() -> Void)?) {
        let highlighterButton = createHighlighterButton(configuration: .plain(), action: highlighterAction)
        let outerStack = UIStackView(arrangedSubviews: [controls, highlighterButton])
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        outerStack.axis = .horizontal
        outerStack.alignment = .center
        outerStack.distribution = .fill
        outerStack.spacing = 16
        addSubview(outerStack)

        let height = outerStack.heightAnchor.constraint(equalToConstant: 38)
        NSLayoutConstraint.activate([
            height,
            controls.playButton.widthAnchor.constraint(equalToConstant: 44),
            controls.pauseButton.widthAnchor.constraint(equalToConstant: 44),
            controls.progressView.widthAnchor.constraint(equalToConstant: 44),
            outerStack.topAnchor.constraint(equalTo: topAnchor),
            outerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 26),
            trailingAnchor.constraint(equalTo: outerStack.trailingAnchor, constant: 8),
            bottomAnchor.constraint(equalTo: outerStack.bottomAnchor)
        ])
        if #unavailable(iOS 26.0) {
            backgroundColor = .systemGray6
            layer.cornerRadius = 19
            layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        }
        heightConstraint = height
    }

    private func setupBottomToolbar(controls: ReadAloudControlsStackView<Delegate>, speechManager: SpeechManager<Delegate>, settingsMenu: UIMenu, highlighterAction: (() -> Void)?) {
        let (leftView, settingsButton, timeButton) = createLeftView()
        if #available(iOS 26.0, *) {
            setupGlass()
        } else {
            setupLegacy()
        }
        self.settingsButton = settingsButton
        remainingTimeButton = timeButton
        observeRemainingTime(speechManager: speechManager)

        func createLeftView() -> (UIView, UIButton, UIButton) {
            let imageConfig = UIImage.SymbolConfiguration(scale: .large)
            let baseConfig: UIButton.Configuration
            if #available(iOS 26.0, *) {
                baseConfig = .glass()
            } else {
                baseConfig = .plain()
            }

            // Settings button
            var config = baseConfig
            config.image = UIImage(systemName: "slider.horizontal.3", withConfiguration: imageConfig)
            config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
            let settingsButton = UIButton(configuration: config)
            settingsButton.translatesAutoresizingMaskIntoConstraints = false
            settingsButton.accessibilityLabel = L10n.Accessibility.Speech.settings
            settingsButton.menu = settingsMenu
            settingsButton.showsMenuAsPrimaryAction = true

            // Remaining time button. It replaces the settings button when the remaining time is low, so it takes over its
            // tap area and menu. The clock image and the time are its own configuration content.
            var timeConfig = baseConfig
            // Glass buttons don't apply the foreground color to the image.
            timeConfig.image = UIImage(systemName: "clock", withConfiguration: UIImage.SymbolConfiguration(scale: .small))?
                .withTintColor(.systemRed, renderingMode: .alwaysOriginal)
            timeConfig.imagePadding = 4
            timeConfig.baseForegroundColor = .systemRed
            timeConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
            timeConfig.titleLineBreakMode = .byTruncatingTail
            timeConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak self] attributes in
                var attributes = attributes
                // The view's traits include its maximum content size.
                attributes.font = .preferredFont(forTextStyle: .caption1, compatibleWith: self?.traitCollection)
                return attributes
            }
            let timeButton = UIButton(configuration: timeConfig)
            timeButton.translatesAutoresizingMaskIntoConstraints = false
            timeButton.contentHorizontalAlignment = .leading
            timeButton.accessibilityLabel = L10n.Accessibility.Speech.settings
            timeButton.menu = settingsMenu
            timeButton.showsMenuAsPrimaryAction = true
            timeButton.isHidden = true

            let container = UIView()
            container.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(settingsButton)
            container.addSubview(timeButton)
            NSLayoutConstraint.activate([
                settingsButton.topAnchor.constraint(equalTo: container.topAnchor),
                settingsButton.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                settingsButton.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                settingsButton.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                timeButton.topAnchor.constraint(equalTo: container.topAnchor),
                timeButton.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                timeButton.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                timeButton.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])

            return (container, settingsButton, timeButton)
        }

        @available(iOS 26.0, *)
        func setupGlass() {
            let highlighterButton = createHighlighterButton(configuration: .glass(), action: highlighterAction)
            settingsButton.pointerStyleProvider = ReaderControlStyle.pointerStyleProvider(circular: true)
            timeButton.pointerStyleProvider = ReaderControlStyle.pointerStyleProvider()
            timeButton.contentHorizontalAlignment = .center
            timeButton.configuration?.contentInsets.leading = 4
            timeButton.configuration?.contentInsets.trailing = 4
            highlighterButton.pointerStyleProvider = ReaderControlStyle.pointerStyleProvider(circular: true)
            setupPlaybackPointers(controls: controls)

            // Larger symbols don't fit the fixed-height glass, so the Large Content Viewer shows them enlarged instead.
            maximumContentSizeCategory = .extraExtraExtraLarge
            addInteraction(UILargeContentViewerInteraction())
            for button in [settingsButton, timeButton, highlighterButton] + controls.arrangedSubviews.compactMap({ $0 as? UIButton }) {
                button.showsLargeContentViewer = true
                button.largeContentTitle = button.accessibilityLabel
            }

            let playback = ReaderControlStyle.makeGlass(corners: .capsule())
            controls.tintColor = .label
            controls.alignment = .fill
            playback.contentView.addSubview(controls)
            addSubview(leftView)
            addSubview(playback)
            addSubview(highlighterButton)

            let height: CGFloat = 48
            let margin: CGFloat = 28
            let minimumSpacing: CGFloat = 8
            let safeArea = safeAreaLayoutGuide
            // In narrow readers the margins shrink first, then playback. The remaining time always fits.
            let leading = leftView.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor, constant: margin)
            leading.priority = .defaultHigh
            let trailing = safeArea.trailingAnchor.constraint(equalTo: highlighterButton.trailingAnchor, constant: margin)
            trailing.priority = .defaultHigh
            let playbackWidth = playback.widthAnchor.constraint(equalToConstant: 168)
            playbackWidth.priority = .defaultHigh + 1
            timeButton.setContentCompressionResistancePriority(.defaultHigh + 2, for: .horizontal)
            // The controls also stay clear of the edge when there's no bottom safe area.
            let bottom = safeArea.bottomAnchor.constraint(equalTo: playback.bottomAnchor)
            bottom.priority = UILayoutPriority(999)

            NSLayoutConstraint.activate([
                playback.topAnchor.constraint(equalTo: topAnchor),
                playback.heightAnchor.constraint(equalToConstant: height),
                playback.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor),
                playbackWidth,
                bottom,
                bottomAnchor.constraint(greaterThanOrEqualTo: playback.bottomAnchor, constant: 12),

                leftView.centerYAnchor.constraint(equalTo: playback.centerYAnchor),
                leftView.heightAnchor.constraint(equalToConstant: height),
                leftView.widthAnchor.constraint(greaterThanOrEqualToConstant: height),
                leading,
                leftView.leadingAnchor.constraint(greaterThanOrEqualTo: safeArea.leadingAnchor, constant: minimumSpacing),
                playback.leadingAnchor.constraint(greaterThanOrEqualTo: leftView.trailingAnchor, constant: minimumSpacing),

                highlighterButton.centerYAnchor.constraint(equalTo: playback.centerYAnchor),
                highlighterButton.heightAnchor.constraint(equalToConstant: height),
                highlighterButton.widthAnchor.constraint(equalToConstant: height),
                trailing,
                safeArea.trailingAnchor.constraint(greaterThanOrEqualTo: highlighterButton.trailingAnchor, constant: minimumSpacing),
                highlighterButton.leadingAnchor.constraint(greaterThanOrEqualTo: playback.trailingAnchor, constant: minimumSpacing),

                controls.topAnchor.constraint(equalTo: playback.contentView.topAnchor),
                controls.bottomAnchor.constraint(equalTo: playback.contentView.bottomAnchor),
                controls.leadingAnchor.constraint(equalTo: playback.contentView.leadingAnchor),
                controls.trailingAnchor.constraint(equalTo: playback.contentView.trailingAnchor)
            ])
        }

        func setupLegacy() {
            let outerStack = UIStackView(arrangedSubviews: [leftView, controls, createHighlighterButton(configuration: .plain(), action: highlighterAction)])
            outerStack.translatesAutoresizingMaskIntoConstraints = false
            outerStack.axis = .horizontal
            outerStack.alignment = .center
            outerStack.distribution = .equalSpacing
            addSubview(outerStack)

            let height = outerStack.heightAnchor.constraint(equalToConstant: 44)
            NSLayoutConstraint.activate([
                height,
                controls.playButton.widthAnchor.constraint(equalToConstant: 64),
                controls.pauseButton.widthAnchor.constraint(equalToConstant: 64),
                controls.progressView.widthAnchor.constraint(equalToConstant: 64),
                outerStack.topAnchor.constraint(equalTo: topAnchor),
                outerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
                trailingAnchor.constraint(equalTo: outerStack.trailingAnchor, constant: 16),
                safeAreaLayoutGuide.bottomAnchor.constraint(equalTo: outerStack.bottomAnchor)
            ])
            backgroundColor = Asset.Colors.navbarBackground.color
            layer.cornerRadius = 0
            heightConstraint = height
        }
    }

    // MARK: - Highlighter Button

    private func createHighlighterButton(configuration: UIButton.Configuration, action: (() -> Void)?) -> UIButton {
        var config = configuration
        config.image = UIImage(systemName: "highlighter", withConfiguration: UIImage.SymbolConfiguration(scale: .large))
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action?() })
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = L10n.Pdf.highlight
        return button
    }

    // MARK: - Remaining Time Observation

    private func observeRemainingTime(speechManager: SpeechManager<Delegate>) {
        speechManager.remainingTime
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] remainingTime in
                self?.updateRemainingTimeDisplay(remainingTime)
            })
            .disposed(by: disposeBag)
    }

    private func updateRemainingTimeDisplay(_ remainingTime: TimeInterval?) {
        guard let remainingTime, RemainingTimeFormatter.isWarning(remainingTime) else {
            settingsButton?.isHidden = false
            remainingTimeButton?.isHidden = true
            // The hidden button shares its width with the settings button.
            remainingTimeButton?.configuration?.title = nil
            return
        }
        settingsButton?.isHidden = true
        remainingTimeButton?.isHidden = false
        let time = RemainingTimeFormatter.formatted(remainingTime)
        remainingTimeButton?.configuration?.title = time
        remainingTimeButton?.accessibilityValue = time
        remainingTimeButton?.largeContentTitle = time
    }
}
