//
//  ReadAloudViewHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 01.07.2025.
//  Copyright © 2025 Corporation for Digital Scholarship. All rights reserved.
//

import AVFAudio
import UIKit

import CocoaLumberjackSwift
import RealmSwift
import RxCocoa
import RxSwift

struct ReadAloudVoiceChange {
    let voice: SpeechVoice
    let preferredLanguage: String?
}

protocol ReadAloudViewDelegate: AnyObject {
    var isNavigationBarHidden: Bool { get }
    func readAloudToolbarChanged(height: CGFloat)
    func addReadAloudControlsViewToAnnotationToolbar(view: AnnotationToolbarLeadingView)
    func removeReadAloudControlsViewFromAnnotationToolbar()
    func clearSpeechHighlight()
    func showSpeechHighlighterOverlay(_ overlay: ReadAloudHighlighterOverlayView, isCompact: Bool, speechControlsView: UIView?, animated: Bool)
    func hideSpeechHighlighterOverlay(_ overlay: ReadAloudHighlighterOverlayView)
    func updateSpeechHighlightStyle(tool: AnnotationTool, color: String)
    func presentReadAloudOnboarding(language: String?, detectedLanguage: String, completion: @escaping (SpeechVoice?) -> Void)
    func presentReadAloudVoicePicker(currentVoice: SpeechVoice, language: String?, detectedLanguage: String, selectionChanged: @escaping (ReadAloudVoiceChange) -> Void)
    func presentReadAloudAddMoreTime()
}

final class ReadAloudViewHandler<Delegate: SpeechManagerDelegate> {
    /// Values that materially change the menu while it is presented. Transient playback states and the formatted
    /// remaining-time text are intentionally excluded so they don't dismiss an open submenu.
    private struct MenuContentState: Equatable {
        let showsRemainingTime: Bool
        let showsWarningGroup: Bool
        let showsContinueWithDowngrade: Bool
        let showsStopAction: Bool
    }

    let navbarButtonTag = 4
    /// Size of the headphones button itself.
    private let navbarHeadphonesButtonSize: CGFloat = 38
    /// Transparent horizontal padding added around the capsule so the bar button matches the standard bar button
    /// footprint and lines up evenly with the system bar buttons next to it.
    private var navbarHeadphonesHorizontalPadding: CGFloat {
        max(0, (CheckboxButton.standardNavigationBarButtonSize - navbarHeadphonesButtonSize) / 2)
    }
    private weak var navbarItemContainer: UIView?
    private weak var navbarHeadphonesButtonRef: UIButton?
    private weak var navbarHeadphonesWarningDot: UIView?
    private weak var navbarBridgeView: UIView?
    private var navbarContainerTrailingConstraint: NSLayoutConstraint?
    /// Plain bar button item used instead of the custom view on phones (see `usesPlainNavbarItem`). Only one of `navbarPlainItem` and
    /// `navbarHeadphonesButtonRef` is ever set.
    private weak var navbarPlainItem: UIBarButtonItem?
    private let navbarPlainItemImageSystemName = "headphones"
    /// On phones the read-aloud controls are always shown in the bottom toolbar, never embedded in the navigation bar item, so the item doesn't
    /// need a custom view. A plain item can also be presented in a vertical navigation bar (e.g. iPhone Duo), which a custom view item can't.
    private var usesPlainNavbarItem: Bool {
        guard #available(iOS 27.0, *) else { return false }
        return UIDevice.current.userInterfaceIdiom == .phone
    }
    private unowned let viewController: UIViewController
    private unowned let documentContainer: UIView
    private unowned let dbStorage: DbStorage
    let speechManager: SpeechManager<Delegate>
    private let key: String
    private let libraryId: LibraryIdentifier
    private let disposeBag: DisposeBag

    /// Debounce before the last speaking position is written to the database, so that a stored position is submitted
    /// once per pause in reading rather than on every sentence. Matches the reader's page-index debounce.
    private let positionStoreDebounce: RxTimeInterval = .seconds(3)

    /// The sentence where reading left off, so that speech can resume from there when the user returns to the same
    /// page. Kept in the database as well (see `storePendingPosition()`), so it also survives closing the document and
    /// is synced to the user's other devices.
    private var lastSpeakingPosition: ReadAloudResumePosition?
    /// Position waiting for the debounce to elapse before it is written to the database, with the timer holding it.
    private var pendingPositionStore: (position: ReadAloudResumePosition, disposeBag: DisposeBag)?
    /// Live database results for the stored position, so a position synced from another device is picked up while the
    /// document is open.
    private var storedPositionToken: NotificationToken?
    /// This flag is used to resume playing read-aloud after a voice has been changed in voice picker.
    private var wasPlayingBeforeVoiceChange: Bool
    private weak var activeOverlay: ReadAloudControlsView<Delegate>?
    private weak var highlighterOverlay: ReadAloudHighlighterOverlayView?
    private var currentMenuContentState: MenuContentState?
    var isHighlighterOverlayVisible: Bool { highlighterOverlay != nil }
    weak var delegate: ReadAloudViewDelegate?
    var isFormSheet: Bool {
        // Detecting horizontalSizeClass == .compact is not reliable, as the controller can still be shown as formSheet even when horizontalSizeClass is .regular. Therefore the safest way to check
        // whether the controller is shown as form sheet or popover is to check view size. However the controller doesn't have to be visible all the time, so when the controller is not visible,
        // we just check the size class. This way there can be discrepancies between popover/formSheet and overlay/toolbar, but realistically most people won't really see this.
        if UIDevice.current.userInterfaceIdiom == .phone {
            return true
        }
        if let presentedViewController = viewController.presentedViewController {
            return viewController.view.frame.width == presentedViewController.view.frame.width
        } else {
            return viewController.traitCollection.horizontalSizeClass == .compact
        }
    }

    init(
        key: String,
        libraryId: LibraryIdentifier,
        viewController: UIViewController,
        documentContainer: UIView,
        delegate: Delegate,
        dbStorage: DbStorage,
        speechPlaybackOwnership: SpeechPlaybackOwnership,
        remoteVoicesController: RemoteVoicesController,
        documentWorkerController: DocumentWorkerController,
        documentPreviewController: DocumentPreviewController
    ) {
        self.key = key
        self.libraryId = libraryId
        self.viewController = viewController
        self.documentContainer = documentContainer
        self.dbStorage = dbStorage
        wasPlayingBeforeVoiceChange = false
        disposeBag = DisposeBag()
        let language = try? dbStorage.perform(request: ReadSpeechLanguageDbRequest(key: key, libraryId: libraryId), on: .main)
        speechManager = SpeechManager(
            delegate: delegate,
            voiceLanguage: language,
            remoteVoiceTier: Defaults.shared.remoteVoiceTier,
            speechPlaybackOwnership: speechPlaybackOwnership,
            remoteVoicesController: remoteVoicesController,
            documentWorkerController: documentWorkerController,
            documentPreviewController: documentPreviewController
        )

        speechManager.onSpeakingPositionChanged = { [weak self] position in
            guard let self else { return }
            lastSpeakingPosition = position
            scheduleStore(position: position)
        }

        observeStoredPosition()
        observeApplicationState()

        speechManager.state
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] state in
                guard let self else { return }
                switch state {
                case .stopped, .outOfCredits:
                    // Reading ended, so the position it stopped at is written right away instead of waiting out the
                    // debounce — the document is often closed right after.
                    storePendingPosition()
                    dismissHighlighterOverlay(confirm: true)
                    self.delegate?.clearSpeechHighlight()
                    hideOverlay()
                    reloadReadAloudButton(isSelected: false, state: state, remainingTime: speechManager.remainingTime.value)

                case .speaking, .paused, .initializing, .loading:
                    reloadReadAloudButton(isSelected: true, state: state, remainingTime: speechManager.remainingTime.value)
                    showOverlayIfNeeded(forType: currentOverlayType(controller: self), state: state)
                }
                updateReadAloudButtonMenu(state: state, remainingTime: speechManager.remainingTime.value)
                if #available(iOS 17.4, *),
                   case .outOfCredits = state,
                   let button = navbarHeadphonesButtonRef,
                   button.window != nil {
                    button.performPrimaryAction()
                }
            })
            .disposed(by: disposeBag)

        speechManager.remainingTime
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] remainingTime in
                guard let self else { return }
                reloadReadAloudButton(isSelected: nil, state: speechManager.state.value, remainingTime: remainingTime)
            })
            .disposed(by: disposeBag)
    }

    deinit {
        // Closing the reader deallocates the handler with the debounce timer, so a position waiting it out would be
        // dropped — and that is exactly the position reading should pick up from next time. Write it now.
        storePendingPosition()
        DDLogInfo("ReadAloudViewHandler deinitialized")
    }

    private func updateReadAloudButtonMenu(state: SpeechState, remainingTime: TimeInterval?) {
        let button = navbarHeadphonesButtonRef
        let item = navbarPlainItem
        guard button != nil || item != nil else { return }
        let currentMenu = button?.menu ?? item?.menu
        let menu: UIMenu?
        if (!state.isStopped || state.isOutOfCredits) && activeOverlay?.type != .bottomToolbar {
            let contentState = makeMenuContentState(state: state, remainingTime: remainingTime)
            if let currentMenu, contentState == currentMenuContentState {
                menu = currentMenu
            } else {
                menu = createReadAloudMenu()
                currentMenuContentState = contentState
            }
        } else {
            menu = nil
            currentMenuContentState = nil
        }
        guard menu !== currentMenu else { return }

        if let button {
            button.menu = menu
            button.showsMenuAsPrimaryAction = menu != nil
        }
        if let item {
            item.menu = menu
            // A bar button item with both a primary action and a menu performs the action on tap and shows the menu only on long press, so the
            // primary action is removed while there is a menu, to show it on tap. A bar button item also can't present its menu programmatically,
            // so unlike the custom button, it doesn't open its menu by itself when out of credits.
            item.primaryAction = menu == nil ? createToggleReadAloudAction() : nil
        }

        func makeMenuContentState(state: SpeechState, remainingTime: TimeInterval?) -> MenuContentState {
            let showsRemainingTime = remainingTime.flatMap({ RemainingTimeFormatter.shouldDisplay($0) }) ?? false
            let showsWarningGroup = remainingTime.flatMap({ RemainingTimeFormatter.isWarning($0) }) ?? false
            let showsContinueWithDowngrade = continueWithDowngradeTitleIfNeeded(remainingTime: remainingTime, voice: speechManager.voice) != nil
            return MenuContentState(
                showsRemainingTime: showsRemainingTime,
                showsWarningGroup: showsWarningGroup,
                showsContinueWithDowngrade: showsContinueWithDowngrade,
                showsStopAction: !state.isOutOfCredits
            )
        }
    }

    private func createReadAloudMenu() -> UIMenu {
        let deferred = UIDeferredMenuElement.uncached { [weak self] completion in
            if let self {
                completion(makeReadAloudMenuChildren(controller: self))
            } else {
                completion([])
            }
        }
        return UIMenu(children: [deferred])

        func makeReadAloudMenuChildren(controller: ReadAloudViewHandler) -> [UIMenuElement] {
            let firstGroup = UIMenu(title: currentVoiceTitle(controller: controller), options: .displayInline, children: createControls(controller: controller))
            firstGroup.preferredElementSize = .medium
            var elements: [UIMenuElement] = [firstGroup]
            if let warningGroup = createWarningGroupIfNeeded(controller: controller) {
                elements.append(warningGroup)
            } else {
                let speedGroup = UIMenu(title: L10n.Speech.speechRate, options: [], children: createSpeedActions(controller: controller))
                elements.append(speedGroup)
            }
            return elements
        }

        func createControls(controller: ReadAloudViewHandler) -> [UIMenuElement] {
            var items: [UIMenuElement] = []
            if let remainingTime = controller.speechManager.remainingTime.value, RemainingTimeFormatter.shouldDisplay(remainingTime) {
                items.append(
                    UIAction(
                        title: RemainingTimeFormatter.formatted(remainingTime),
                        image: UIImage(systemName: "clock"),
                        attributes: RemainingTimeFormatter.isWarning(remainingTime) ? [.destructive] : []
                    ) { [weak controller] _ in
                        guard let controller else { return }
                        presentVoicePicker(controller: controller)
                    }
                )
            }
            items.append(UIAction(title: L10n.Speech.switch, image: UIImage(systemName: "person.wave.2")) { [weak controller] _ in
                guard let controller else { return }
                presentVoicePicker(controller: controller)
            })
            if !controller.speechManager.state.value.isOutOfCredits {
                items.append(UIAction(title: L10n.Speech.stop, image: UIImage(systemName: "square.fill")) { [weak controller] _ in
                    controller?.speechManager.stop()
                })
            }
            return items
        }

        func presentVoicePicker(controller: ReadAloudViewHandler) {
            guard let voice = controller.speechManager.voice else { return }
            let state = controller.speechManager.state.value
            controller.wasPlayingBeforeVoiceChange = state.isSpeakingOrLoading || state.isOutOfCredits
            controller.speechManager.pause()
            controller.delegate?.presentReadAloudVoicePicker(
                currentVoice: voice,
                language: controller.speechManager.language,
                detectedLanguage: controller.speechManager.detectedLanguage
            ) { [weak controller] change in
                guard let controller else { return }
                processVoiceChange(change, controller: controller)
            }
        }

        func processVoiceChange(_ change: ReadAloudVoiceChange, controller: ReadAloudViewHandler) {
            try? controller.dbStorage.perform(request: SetSpeechLanguageDbRequest(key: controller.key, libraryId: controller.libraryId, language: change.preferredLanguage), on: .main)
            controller.speechManager.set(voice: change.voice, preferredLanguage: change.preferredLanguage)
            if controller.wasPlayingBeforeVoiceChange {
                controller.speechManager.resume()
                controller.wasPlayingBeforeVoiceChange = false
            }
        }

        func createWarningGroupIfNeeded(controller: ReadAloudViewHandler) -> UIMenu? {
            guard let remainingTime = controller.speechManager.remainingTime.value, RemainingTimeFormatter.isWarning(remainingTime) else { return nil }
            var items: [UIMenuElement] = []
            items.append(UIAction(title: L10n.Speech.addTime, image: nil) { [weak controller] _ in
                controller?.delegate?.presentReadAloudAddMoreTime()
            })
            if let title = controller.continueWithDowngradeTitleIfNeeded(remainingTime: remainingTime, voice: controller.speechManager.voice) {
                items.append(UIAction(title: title, image: nil) { [weak controller] _ in
                    controller?.speechManager.downgradeVoiceTierAndContinue()
                })
            }
            return UIMenu(title: "", image: nil, options: [.displayInline], children: items)
        }

        func createSpeedActions(controller: ReadAloudViewHandler) -> [UIMenuElement] {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = 2
            let rates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5, 2.75, 3]
            let currentRate = controller.speechManager.speechRateModifier
            return rates.map { rate in
                let title = (formatter.string(from: NSNumber(value: rate)) ?? "") + "×"
                let action = UIAction(title: title) { [weak controller] _ in
                    controller?.speechManager.set(rateModifier: rate)
                }
                if abs(rate - currentRate) < 0.001 {
                    action.state = .on
                }
                return action
            }
        }

        func currentVoiceTitle(controller: ReadAloudViewHandler) -> String {
            guard let voice = controller.speechManager.voice else { return L10n.Speech.voice }
            switch voice {
            case .local(let value):
                return value.name

            case .remote(let value):
                return value.label
            }
        }
    }

    private func continueWithDowngradeTitleIfNeeded(remainingTime: TimeInterval?, voice: SpeechVoice?) -> String? {
        guard let remainingTime, remainingTime <= 0 else { return nil }
        switch voice {
        case .remote(let remoteVoice):
            switch remoteVoice.tier {
            case .premium:
                return L10n.Speech.continueStandard

            case .standard:
                return L10n.Speech.continueLocal
            }

        case .local, .none:
            return nil
        }
    }

    func createReadAloudButton(isSelected: Bool, isEnabled: Bool = true) -> UIBarButtonItem {
        if usesPlainNavbarItem {
            return createPlainItem()
        }

        let button = createHeadphonesButton()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.showsLargeContentViewer = true
        button.accessibilityLabel = L10n.Accessibility.Speech.showSpeech
        button.isSelected = isSelected
        button.isEnabled = isEnabled
        button.addAction(
            UIAction(handler: { [weak self] _ in
                self?.toggleReadAloud()
            }),
            for: .touchUpInside
        )

        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(button)

        let dotSize: CGFloat = 10
        let warningDot = UIView()
        warningDot.translatesAutoresizingMaskIntoConstraints = false
        warningDot.backgroundColor = .systemRed
        warningDot.layer.cornerRadius = dotSize / 2
        warningDot.isUserInteractionEnabled = false
        warningDot.isHidden = !showsRemainingTimeWarning(state: speechManager.state.value, remainingTime: speechManager.remainingTime.value)
        container.addSubview(warningDot)

        // Match the horizontal footprint of the system bar buttons next to it.
        let hPadding = navbarHeadphonesHorizontalPadding
        let trailing = container.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: hPadding)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: hPadding),
            button.topAnchor.constraint(equalTo: container.topAnchor),
            button.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            button.widthAnchor.constraint(equalToConstant: navbarHeadphonesButtonSize),
            button.heightAnchor.constraint(equalToConstant: navbarHeadphonesButtonSize),
            trailing,
            warningDot.widthAnchor.constraint(equalToConstant: dotSize),
            warningDot.heightAnchor.constraint(equalToConstant: dotSize),
            warningDot.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -2),
            warningDot.topAnchor.constraint(equalTo: button.topAnchor, constant: 2)
        ])

        let item = UIBarButtonItem(customView: container)
        item.tag = navbarButtonTag
        navbarItemContainer = container
        navbarHeadphonesButtonRef = button
        navbarHeadphonesWarningDot = warningDot
        navbarContainerTrailingConstraint = trailing
        return item

        func createHeadphonesButton() -> UIButton {
            let image = UIImage(systemName: "headphones", withConfiguration: UIImage.SymbolConfiguration(scale: .large))?.withRenderingMode(.alwaysTemplate)
            if #available(iOS 26.0, *) {
                // Tint the entire selected symbol on the shared glass so the headphones show the material underneath.
                let selectedImage = UIImage(
                    systemName: "headphones.circle.fill",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: navbarHeadphonesButtonSize, weight: .regular, scale: .medium)
                )?.withRenderingMode(.alwaysTemplate)
                var configuration = UIButton.Configuration.plain()
                configuration.automaticallyUpdateForSelection = false
                configuration.background.backgroundColor = .clear
                configuration.contentInsets = .zero
                let button = UIButton(configuration: configuration)
                button.configurationUpdateHandler = { button in
                    button.configuration?.image = button.isSelected ? selectedImage : image
                    button.tintColor = button.isSelected ? Asset.Colors.zoteroBlue.color : nil
                }
                return button
            } else {
                let button = CheckboxButton(
                    image: image,
                    contentInsets: NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8),
                    cornerStyle: .capsule
                )
                button.deselectedTintColor = isEnabled ? Asset.Colors.zoteroBlueWithDarkMode.color : .gray
                button.selectedBackgroundColor = Asset.Colors.zoteroBlue.color
                button.selectedTintColor = .white
                return button
            }
        }

        func createPlainItem() -> UIBarButtonItem {
            // The title isn't shown with the image, but is used by the overflow menu and the large content viewer. Both are also set on the item
            // itself, not only on its primary action, since the primary action is removed while the item shows a menu.
            let item = UIBarButtonItem(
                title: L10n.Speech.title,
                image: UIImage(systemName: navbarPlainItemImageSystemName),
                primaryAction: createToggleReadAloudAction()
            )
            item.accessibilityLabel = L10n.Accessibility.Speech.showSpeech
            item.tag = navbarButtonTag
            item.isEnabled = isEnabled
            updateSelection(of: item, isSelected: isSelected)
            updateWarningBadge(
                of: item,
                isVisible: showsRemainingTimeWarning(state: speechManager.state.value, remainingTime: speechManager.remainingTime.value)
            )
            navbarPlainItem = item
            return item
        }
    }

    func enableReadAloudButton() {
        navbarPlainItem?.isEnabled = true
        (navbarHeadphonesButtonRef as? CheckboxButton)?.deselectedTintColor = Asset.Colors.zoteroBlueWithDarkMode.color
        navbarHeadphonesButtonRef?.isEnabled = true
    }

    private func createToggleReadAloudAction() -> UIAction {
        return UIAction(title: L10n.Speech.title, image: UIImage(systemName: navbarPlainItemImageSystemName)) { [weak self] _ in
            self?.toggleReadAloud()
        }
    }

    /// Selection follows the speech state, rather than toggling on tap (`changesSelectionAsPrimaryAction`), since starting read aloud can be
    /// cancelled (e.g. in onboarding) or fail.
    private func updateSelection(of item: UIBarButtonItem, isSelected: Bool) {
        item.isSelected = isSelected
        item.tintColor = isSelected ? Asset.Colors.zoteroBlue.color : nil
    }

    /// Plain item counterpart of the custom view's warning dot.
    private func updateWarningBadge(of item: UIBarButtonItem, isVisible: Bool) {
        guard #available(iOS 27.0, *) else { return }
        // `UIBarButtonItem.Badge` is main actor isolated, unlike most of UIKit, and this handler isn't. Dispatching to the main queue runs the
        // closure on the main actor, without a runtime check that would trap in release builds. Updates are applied in order, so the last one wins.
        DispatchQueue.main.async { [weak item] in
            guard let item else { return }
            let badge: UIBarButtonItem.Badge?
            if isVisible {
                var indicator = UIBarButtonItem.Badge.indicator()
                indicator.backgroundColor = .systemRed
                badge = indicator
            } else {
                badge = nil
            }
            guard item.badge != badge else { return }
            item.badge = badge
            // A vertical navigation bar (e.g. iPhone Duo) doesn't redraw an item whose badge changes while it's shown, unlike a horizontal one.
            // Toggling the item's visibility makes it redraw, without visible flicker.
            item.isHidden = true
            item.isHidden = false
        }
    }

    private func showsRemainingTimeWarning(state: SpeechState, remainingTime: TimeInterval?) -> Bool {
        return !state.isStopped && isRemainingTimeWarning(remainingTime)

        func isRemainingTimeWarning(_ remainingTime: TimeInterval?) -> Bool {
            return remainingTime.flatMap({ RemainingTimeFormatter.isWarning($0) }) ?? false
        }
    }

    func toggleReadAloud() {
        if speechManager.state.value.isStopped {
            startReadAloud()
        } else {
            speechManager.stop()
        }
    }

    private func startReadAloud() {
        if Defaults.shared.didShowReadAloudOnboarding {
            startOrResumeSpeech()
        } else {
            delegate?.presentReadAloudOnboarding(
                language: speechManager.language,
                detectedLanguage: speechManager.detectedLanguage
            ) { [weak self] selectedVoice in
                guard let self, let selectedVoice else { return }
                Defaults.shared.didShowReadAloudOnboarding = true
                speechManager.set(voice: selectedVoice, preferredLanguage: nil)
                startOrResumeSpeech()
            }
        }
    }

    func startOrResumeSpeech() {
        if speechManager.state.value.isPaused {
            speechManager.resume()
        } else if let lastSpeakingPosition {
            // Resume from where reading left off, scrolling to that page if the user has moved elsewhere since.
            speechManager.start(.resume(lastSpeakingPosition))
        } else {
            speechManager.start(.currentPage)
        }
    }

    // MARK: - Session hand off

    /// Sentence the session is at and whether it's paused, `nil` when there is no session. Lets another reader of the
    /// same document continue the session where this one left off.
    var activeHandOff: ReadAloudHandOff? {
        let state = speechManager.state.value
        guard !state.isStopped, let lastSpeakingPosition else { return nil }
        return ReadAloudHandOff(position: lastSpeakingPosition, isPaused: state.isPaused)
    }

    /// Stops the session and reports where it left off, for another reader of the same document to continue from.
    func stopForHandOff() -> ReadAloudHandOff? {
        guard let handOff = activeHandOff else { return nil }
        speechManager.stop()
        return handOff
    }

    /// Continues a session handed over by another reader of the same document at the sentence it was at. A paused session stays paused
    /// at the sentence, it's not played until the user resumes it.
    func continueHandedOffSession(_ handOff: ReadAloudHandOff) {
        lastSpeakingPosition = handOff.position
        speechManager.start(.resume(handOff.position), paused: handOff.isPaused)
    }

    /// Hands over the position stored for this document (read with the rest of the document data), so that reading can
    /// pick up where it left off the last time the document was open. Ignored once reading has started, so that a
    /// late-arriving load doesn't move the current session.
    func set(storedPosition: ReadAloudResumePosition?) {
        guard let storedPosition, lastSpeakingPosition == nil, speechManager.state.value.isStoppedOrOutOfCredits else { return }
        lastSpeakingPosition = storedPosition
    }

    /// Schedules the debounced write of `position` to the database. The position is submitted to the backend from
    /// there, the same way the reader's page index is.
    private func scheduleStore(position: ReadAloudResumePosition) {
        let disposeBag = DisposeBag()
        pendingPositionStore = (position, disposeBag)

        Single<Int>.timer(positionStoreDebounce, scheduler: MainScheduler.instance)
            .subscribe(onSuccess: { [weak self] _ in
                self?.storePendingPosition()
            })
            .disposed(by: disposeBag)
    }

    private func storePendingPosition() {
        guard let (position, _) = pendingPositionStore else { return }
        pendingPositionStore = nil
        do {
            try dbStorage.perform(request: StoreLastReadAloudPositionDbRequest(key: key, libraryId: libraryId, position: position), on: .main)
        } catch let error {
            DDLogError("ReadAloudViewHandler: can't store read aloud position - \(error)")
        }
    }

    /// Writes a position that is still waiting out the debounce when the app stops being active. It can be terminated
    /// while in the background, where `deinit` never runs. Mirrors how `LastReadWatcher` flushes its pending update.
    private func observeApplicationState() {
        Observable.merge(
            NotificationCenter.default.rx.notification(UIApplication.willResignActiveNotification),
            NotificationCenter.default.rx.notification(UIScene.didEnterBackgroundNotification),
            NotificationCenter.default.rx.notification(UIApplication.willTerminateNotification)
        )
        .observe(on: MainScheduler.instance)
        .subscribe(onNext: { [weak self] _ in
            self?.storePendingPosition()
        })
        .disposed(by: disposeBag)
    }

    /// Picks up a position stored for this document while it is open — a sync from another device, say. Reading is
    /// never interrupted by it: the new position only replaces the one playback would resume from, and while read aloud
    /// is running it is ignored altogether (the running session keeps reporting its own position anyway).
    private func observeStoredPosition() {
        do {
            let results = try dbStorage.perform(request: ReadLastReadAloudPositionDbRequest(attachmentKey: key, libraryId: libraryId), on: .main)
            storedPositionToken = results.observe({ [weak self] changes in
                guard let self else { return }
                switch changes {
                case .update(let results, _, let insertions, let modifications):
                    guard !insertions.isEmpty || !modifications.isEmpty, speechManager.state.value.isStoppedOrOutOfCredits else { return }
                    guard let position = results.first.flatMap({ $0.deleted ? nil : $0.position }) else { return }
                    lastSpeakingPosition = position

                case .initial:
                    break

                case .error(let error):
                    DDLogError("ReadAloudViewHandler: read aloud position observing error - \(error)")
                }
            })
        } catch let error {
            DDLogError("ReadAloudViewHandler: can't observe read aloud position - \(error)")
        }
    }

    private func currentOverlayType(controller: ReadAloudViewHandler<Delegate>) -> ReadAloudControlsView<Delegate>.Kind {
        if controller.isFormSheet {
            return .bottomToolbar
        } else if !(controller.delegate?.isNavigationBarHidden ?? true) {
            return .navbar
        } else {
            return .annotationToolbar
        }
    }

    private func reloadReadAloudButton(isSelected: Bool?, state: SpeechState, remainingTime: TimeInterval?) {
        if let isSelected {
            navbarHeadphonesButtonRef?.isSelected = isSelected
            if let navbarPlainItem {
                updateSelection(of: navbarPlainItem, isSelected: isSelected)
            }
        }
        let showsWarning = showsRemainingTimeWarning(state: state, remainingTime: remainingTime)
        navbarHeadphonesWarningDot?.isHidden = !showsWarning
        if let navbarPlainItem {
            updateWarningBadge(of: navbarPlainItem, isVisible: showsWarning)
        }
    }

    func readAloudControlsShouldChange(isNavbarHidden: Bool) {
        guard activeOverlay != nil else { return }
        let type: ReadAloudControlsView<Delegate>.Kind
        if isFormSheet {
            type = .bottomToolbar
        } else if !isNavbarHidden {
            type = .navbar
        } else {
            type = .annotationToolbar
        }
        let state = speechManager.state.value
        showOverlayIfNeeded(forType: type, state: state)
        updateReadAloudButtonMenu(state: state, remainingTime: speechManager.remainingTime.value)
        repositionHighlighterOverlayIfNeeded()
    }

    private func repositionHighlighterOverlayIfNeeded() {
        guard let oldOverlay = highlighterOverlay else { return }
        delegate?.hideSpeechHighlighterOverlay(oldOverlay)
        let newOverlay = ReadAloudHighlighterOverlayView(
            isCompact: isFormSheet,
            annotationTool: oldOverlay.selectedAnnotationTool,
            annotationColor: oldOverlay.selectedColor
        )
        newOverlay.update(text: oldOverlay.currentText)
        newOverlay.deleteAction = oldOverlay.deleteAction
        newOverlay.backwardAction = oldOverlay.backwardAction
        newOverlay.forwardAction = oldOverlay.forwardAction
        newOverlay.skipBackwardAction = oldOverlay.skipBackwardAction
        newOverlay.skipForwardAction = oldOverlay.skipForwardAction
        newOverlay.annotationToolChanged = oldOverlay.annotationToolChanged
        newOverlay.annotationColorChanged = oldOverlay.annotationColorChanged
        newOverlay.onMenuPresented = oldOverlay.onMenuPresented
        newOverlay.onMenuDismissed = oldOverlay.onMenuDismissed
        highlighterOverlay = newOverlay
        delegate?.showSpeechHighlighterOverlay(newOverlay, isCompact: isFormSheet, speechControlsView: activeOverlay, animated: false)
    }

    private func showOverlayIfNeeded(forType type: ReadAloudControlsView<Delegate>.Kind, state: SpeechState) {
        guard state != .stopped, activeOverlay?.type != type else { return }

        if let activeOverlay {
            remove(activeControls: activeOverlay)
        }

        let highlighterAction: (() -> Void)?
        switch type {
        case .navbar, .bottomToolbar:
            highlighterAction = { [weak self] in self?.toggleHighlighterOverlay() }

        case .annotationToolbar:
            highlighterAction = nil
        }
        let playAction: () -> Void = { [weak self] in self?.startOrResumeSpeech() }
        let overlay = ReadAloudControlsView(
            type: type,
            speechManager: speechManager,
            playAction: playAction,
            settingsMenu: createReadAloudMenu(),
            highlighterAction: highlighterAction
        )
        activeOverlay = overlay

        switch type {
        case .bottomToolbar:
            showAsBottomToolbar()

        case .annotationToolbar:
            delegate?.addReadAloudControlsViewToAnnotationToolbar(view: overlay)

        case .navbar:
            showInNavigationBar()
        }

        func showAsBottomToolbar() {
            viewController.view.insertSubview(overlay, belowSubview: documentContainer)

            NSLayoutConstraint.activate([
                overlay.bottomAnchor.constraint(equalTo: viewController.view.bottomAnchor),
                overlay.leadingAnchor.constraint(equalTo: documentContainer.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: documentContainer.trailingAnchor)
            ])

            viewController.view.layoutIfNeeded()
            delegate?.readAloudToolbarChanged(height: overlay.frame.height)
            viewController.view.layoutIfNeeded()
        }

        func showInNavigationBar() {
            guard let container = navbarItemContainer,
                  let button = navbarHeadphonesButtonRef,
                  let oldTrailing = navbarContainerTrailingConstraint
            else { return }

            oldTrailing.isActive = false

            // Only the pre-glass controls need a background joining them to the headphones.
            if #unavailable(iOS 26.0) {
                let bridge = UIView()
                bridge.translatesAutoresizingMaskIntoConstraints = false
                bridge.backgroundColor = .systemGray6
                container.insertSubview(bridge, belowSubview: button)
                navbarBridgeView = bridge
                NSLayoutConstraint.activate([
                    bridge.leadingAnchor.constraint(equalTo: button.centerXAnchor),
                    bridge.topAnchor.constraint(equalTo: container.topAnchor),
                    bridge.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                    bridge.trailingAnchor.constraint(equalTo: button.trailingAnchor)
                ])
            }

            overlay.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(overlay)

            let newTrailing = container.trailingAnchor.constraint(equalTo: overlay.trailingAnchor)
            NSLayoutConstraint.activate([
                overlay.leadingAnchor.constraint(equalTo: button.trailingAnchor),
                overlay.topAnchor.constraint(equalTo: container.topAnchor),
                overlay.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                newTrailing
            ])
            navbarContainerTrailingConstraint = newTrailing
        }
    }

    private func toggleHighlighterOverlay() {
        if highlighterOverlay != nil {
            dismissHighlighterOverlay(confirm: true)
            return
        }
        guard let result = speechManager.startHighlightSession() else { return }
        let overlay = ReadAloudHighlighterOverlayView(
            isCompact: isFormSheet,
            annotationTool: speechManager.highlightAnnotationTool,
            annotationColor: speechManager.highlightAnnotationColor
        )
        overlay.update(text: result.text)
        overlay.deleteAction = { [weak self] in
            self?.dismissHighlighterOverlay(confirm: false)
        }
        overlay.backwardAction = { [weak self] in
            guard let self, let result = speechManager.moveHighlightBackward() else { return }
            self.highlighterOverlay?.update(text: result.text)
        }
        overlay.forwardAction = { [weak self] in
            guard let self, let result = speechManager.moveHighlightForward() else { return }
            self.highlighterOverlay?.update(text: result.text)
        }
        overlay.skipBackwardAction = { [weak self] in
            guard let self, let result = speechManager.extendHighlightBackward() else { return }
            self.highlighterOverlay?.update(text: result.text)
        }
        overlay.skipForwardAction = { [weak self] in
            guard let self, let result = speechManager.extendHighlightForward() else { return }
            self.highlighterOverlay?.update(text: result.text)
        }
        overlay.annotationToolChanged = { [weak self] tool in
            guard let self else { return }
            speechManager.setHighlightAnnotationTool(tool)
            delegate?.updateSpeechHighlightStyle(tool: tool, color: speechManager.highlightAnnotationColor)
        }
        overlay.annotationColorChanged = { [weak self] color in
            guard let self else { return }
            speechManager.setHighlightAnnotationColor(color)
            delegate?.updateSpeechHighlightStyle(tool: speechManager.highlightAnnotationTool, color: color)
        }
        overlay.onMenuPresented = { [weak self] in
            self?.speechManager.stopHighlightInactivityTimer()
        }
        overlay.onMenuDismissed = { [weak self] in
            self?.speechManager.startHighlightInactivityTimer()
        }
        speechManager.onHighlightSessionTimedOut = { [weak self] in
            self?.dismissHighlighterOverlay(confirm: true)
        }
        highlighterOverlay = overlay
        delegate?.showSpeechHighlighterOverlay(overlay, isCompact: isFormSheet, speechControlsView: activeOverlay, animated: true)
    }

    private func dismissHighlighterOverlay(confirm: Bool) {
        if confirm {
            speechManager.endHighlightSession()
        } else {
            speechManager.cancelHighlightSession()
        }
        speechManager.onHighlightSessionTimedOut = nil
        guard let overlay = highlighterOverlay else { return }
        delegate?.hideSpeechHighlighterOverlay(overlay)
        highlighterOverlay = nil
    }

    func confirmActiveHighlightSession() {
        guard highlighterOverlay != nil else { return }
        dismissHighlighterOverlay(confirm: true)
    }

    func cancelActiveHighlightSession() {
        guard highlighterOverlay != nil else { return }
        dismissHighlighterOverlay(confirm: false)
    }

    func performHighlighterAction(_ action: (ReadAloudHighlighterOverlayView) -> Void) {
        guard let overlay = highlighterOverlay else { return }
        action(overlay)
    }

    private func hideOverlay() {
        guard let activeOverlay else { return }
        remove(activeControls: activeOverlay)
        self.activeOverlay = nil
        viewController.view.layoutIfNeeded()
    }

    private func remove(activeControls: ReadAloudControlsView<Delegate>) {
        switch activeControls.type {
        case .navbar:
            navbarBridgeView?.removeFromSuperview()
            navbarBridgeView = nil
            activeControls.removeFromSuperview()
            if let container = navbarItemContainer, let button = navbarHeadphonesButtonRef {
                navbarContainerTrailingConstraint?.isActive = false
                let restored = container.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: navbarHeadphonesHorizontalPadding)
                restored.isActive = true
                navbarContainerTrailingConstraint = restored
            }

        case .bottomToolbar:
            delegate?.readAloudToolbarChanged(height: 0)
            activeControls.removeFromSuperview()

        case .annotationToolbar:
            delegate?.removeReadAloudControlsViewFromAnnotationToolbar()
        }
    }
}
