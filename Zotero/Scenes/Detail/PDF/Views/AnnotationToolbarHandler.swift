//
//  AnnotationToolbarHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 06.09.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

protocol AnnotationToolbarHandlerDelegate: AnyObject {
    var toolbarState: AnnotationToolbarHandler.State { get set }
    var statusBarVisible: Bool { get set }
    var isNavigationBarHidden: Bool { get }
    var containerView: UIView { get }
    var additionalToolbarInsets: NSDirectionalEdgeInsets { get }

    func verticalToolbarBottomLimit(for position: AnnotationToolbarHandler.State.Position) -> CGFloat
    func layoutIfNeeded()
    func setNeedsLayout()
    func hideSidebarIfNeeded(forPosition position: AnnotationToolbarHandler.State.Position, isToolbarSmallerThanMinWidth: Bool, animated: Bool)
    func setNavigationBar(hidden: Bool, animated: Bool)
    func setNavigationBar(alpha: CGFloat)
    func setDocumentInterface(hidden: Bool)
    func annotationToolbarWillChange(state: AnnotationToolbarHandler.State, statusBarVisible: Bool)
    func topDidChange(forToolbarState state: AnnotationToolbarHandler.State)
    func updateStatusBar()
}

final class AnnotationToolbarHandler: NSObject {
    struct State: Codable, Equatable {
        enum Position: Int, Codable, CaseIterable {
            case leading = 0
            case trailing = 1
            case top = 2
            case pinned = 3

            func side(pinnedTo side: Position?) -> Position? {
                switch self {
                case .leading, .trailing:
                    return self

                case .top:
                    return nil

                case .pinned:
                    return side
                }
            }
        }

        let position: Position
        let visible: Bool
    }

    private unowned let controller: AnnotationToolbarViewController
    private unowned let delegate: AnnotationToolbarHandlerDelegate
    private var navigationBarHeight: CGFloat {
        return controller.navigationController?.navigationBar.bounds.height ?? 0
    }

    private let previewBackgroundColor: UIColor
    private let previewDashColor: UIColor
    private let previewSelectedBackgroundColor: UIColor
    private let previewSelectedDashColor: UIColor
    private let disposeBag: DisposeBag

    private var toolbarInitialFrame: CGRect?
    private var toolbarTop: NSLayoutConstraint!
    private var toolbarLeading: NSLayoutConstraint!
    private var toolbarTrailing: NSLayoutConstraint!
    private var horizontalConstraints: [NSLayoutConstraint] = []
    // Keep the inputs for the current constraints so layout callbacks don't read UserDefaults.
    private var activeLayout: (state: State, statusBarVisible: Bool, top: CGFloat, sharedBar: CGRect?)?
    /// The latest interface visibility this window applied, also while the toolbar is hidden. Animation completions
    /// compare against it, because the interface can be shown or hidden before they run.
    private var interfaceVisible = true
    weak var dragHandleLongPressRecognizer: UILongPressGestureRecognizer!
    private let toolbarPreviewsOverlay = UIView()
    private var previews: [State.Position: DashedView] = [:]
    private var previewFrames: [State.Position: CGRect] = [:]
    private var highlightedPosition: State.Position?

    @MainActor
    init(controller: AnnotationToolbarViewController, delegate: AnnotationToolbarHandlerDelegate) {
        self.controller = controller
        self.delegate = delegate
        previewDashColor = Asset.Colors.zoteroBlueWithDarkMode.color.withAlphaComponent(0.5)
        previewBackgroundColor = Asset.Colors.zoteroBlueWithDarkMode.color.withAlphaComponent(0.15)
        previewSelectedDashColor = Asset.Colors.zoteroBlueWithDarkMode.color
        previewSelectedBackgroundColor = Asset.Colors.zoteroBlueWithDarkMode.color.withAlphaComponent(0.5)
        disposeBag = DisposeBag()

        super.init()

        setupController()
        createViewsWithConstraints()
        createGestureRecognizers()
        if #available(iOS 27.1, *) {
            delegate.containerView.registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { [weak self] (view: UIView, previous: UITraitCollection) in
                guard let self, previous.verticalBarEdge != view.traitCollection.verticalBarEdge else { return }
                cancelDrag()
                guard let activeLayout else { return }
                setConstraints(for: activeLayout.state, statusBarVisible: activeLayout.statusBarVisible)
                self.delegate.topDidChange(forToolbarState: activeLayout.state)
            }
        }

        func setupController() {
            controller.view.translatesAutoresizingMaskIntoConstraints = false
            controller.view.setContentHuggingPriority(.required, for: .horizontal)
            controller.view.setContentHuggingPriority(.required, for: .vertical)
        }

        func createViewsWithConstraints() {
            let containerView = delegate.containerView
            let toolbarView = controller.view!

            toolbarLeading = toolbarView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor)
            toolbarTrailing = containerView.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor)
            toolbarTop = toolbarView.topAnchor.constraint(equalTo: containerView.topAnchor)
            NSLayoutConstraint.activate([toolbarTop, toolbarLeading])

            toolbarPreviewsOverlay.frame = containerView.bounds
            toolbarPreviewsOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            toolbarPreviewsOverlay.isUserInteractionEnabled = false
            toolbarPreviewsOverlay.isHidden = true
            containerView.insertSubview(toolbarPreviewsOverlay, belowSubview: toolbarView)
            for position in State.Position.allCases {
                let vertical = position == .leading || position == .trailing
                let radius: CGFloat
                if #available(iOS 26.0, *) {
                    radius = (vertical ? AnnotationToolbarLayout.vertical : .horizontal).thickness / 2
                } else {
                    radius = vertical ? 8 : 0
                }
                let preview = DashedView(type: .rounded(cornerRadius: radius))
                preview.layer.masksToBounds = true
                toolbarPreviewsOverlay.addSubview(preview)
                previews[position] = preview
            }
        }

        func createGestureRecognizers() {
            let panRecognizer = UIPanGestureRecognizer()
            panRecognizer.delegate = self
            panRecognizer.rx.event
                .subscribe(onNext: { [weak self] recognizer in
                    self?.toolbarDidPan(recognizer: recognizer)
                })
                .disposed(by: disposeBag)
            controller.view.addGestureRecognizer(panRecognizer)

            let longPressRecognizer = UILongPressGestureRecognizer()
            longPressRecognizer.delegate = self
            longPressRecognizer.rx.event
                .subscribe(onNext: { [weak self] recognizer in
                    self?.didTapToolbar(recognizer: recognizer)
                })
                .disposed(by: disposeBag)
            dragHandleLongPressRecognizer = longPressRecognizer
            controller.view.addGestureRecognizer(longPressRecognizer)
        }
    }

    // MARK: - Layout

    // Persist only the user's choice to replace navigation. Its edge can change while it is hidden.
    private var pinnedSide: State.Position? {
        guard #available(iOS 27.1, *) else { return nil }
        switch delegate.containerView.traitCollection.verticalBarEdge {
        case .unspecified:
            return nil

        case .leading:
            return .leading

        case .trailing:
            return .trailing

        @unknown default:
            return nil
        }
    }

    private func rotation(for position: State.Position) -> AnnotationToolbarViewController.Rotation {
        return position.side(pinnedTo: pinnedSide) == nil ? .horizontal : .vertical
    }

    func performInitialLayout() {
        controller.set(rotation: rotation(for: delegate.toolbarState.position))
        delegate.layoutIfNeeded()
    }
    
    func viewIsAppearing(editingEnabled: Bool) {
        let state = delegate.toolbarState
        let statusBarVisible = delegate.statusBarVisible
        setConstraints(for: state, statusBarVisible: statusBarVisible)
        delegate.topDidChange(forToolbarState: state)
        if state.visible && editingEnabled {
            showAnnotationToolbar(state: state, statusBarVisible: statusBarVisible, animated: false)
        } else {
            hideAnnotationToolbar(newState: state, statusBarVisible: statusBarVisible, animated: false)
        }
    }

    func viewWillTransitionToNewSize() {
        cancelDrag()
        controller.prepareForSizeChange()
        let state = delegate.toolbarState
        setConstraints(for: state, statusBarVisible: delegate.statusBarVisible)
        delegate.topDidChange(forToolbarState: state)
        delegate.layoutIfNeeded()
        controller.sizeDidChange()
    }

    func interfaceVisibilityDidChange() {
        let state = delegate.toolbarState
        delegate.topDidChange(forToolbarState: state)
        setConstraints(for: state, statusBarVisible: delegate.statusBarVisible)
    }

    func readerDidLayout() {
        guard let activeLayout, toolbarInitialFrame == nil, !controller.view.isHidden else { return }
        let position = activeLayout.state.position
        if let side = position.side(pinnedTo: pinnedSide) {
            layoutVerticalToolbar(side: side, pinned: position == .pinned, statusBarVisible: activeLayout.statusBarVisible)
        } else if position == .top && horizontalSpace < AnnotationToolbarLayout.horizontal.minimumLength {
            controller.delegate?.closeAnnotationToolbar()
        }
    }

    private var horizontalSpace: CGFloat {
        let container = delegate.containerView
        let insets = delegate.additionalToolbarInsets
        if #available(iOS 26.0, *) {
            let span = horizontalSpan(besideSidebar: true)
            return span.maxX - span.minX
        } else {
            return container.bounds.width - max(container.safeAreaInsets.left, insets.leading) - max(container.safeAreaInsets.right, insets.trailing)
        }
    }

    /// Where Top starts beside a visible sidebar. The sidebar covers the leading safe area, including a vertical navigation
    /// bar, so Top keeps the vertical toolbars' inset from the sidebar instead of adding the sidebar to the margins.
    private var sidebarLeading: CGFloat? {
        let sidebar = delegate.additionalToolbarInsets.leading
        guard sidebar > 0 else { return nil }
        return sidebar + AnnotationToolbarLayout.regularInset
    }

    /// The horizontal toolbar's span within the container's margins, before window controls and shared bars.
    @available(iOS 26.0, *)
    private func horizontalSpan(besideSidebar: Bool) -> (minX: CGFloat, maxX: CGFloat) {
        let margins = delegate.containerView.layoutMarginsGuide.layoutFrame
        guard besideSidebar else { return (margins.minX, margins.maxX) }
        return (max(margins.minX, sidebarLeading ?? 0), margins.maxX - max(0, delegate.additionalToolbarInsets.trailing))
    }

    func documentTopOffset(for state: State) -> CGFloat {
        let offsets = topOffsets(statusBarVisible: delegate.statusBarVisible)
        guard state.visible else { return offsets.total }
        switch state.position {
        case .leading, .trailing:
            return offsets.total

        case .top:
            return offsets.total + AnnotationToolbarLayout.horizontalBarHeight

        case .pinned:
            return offsets.pinned + (pinnedSide == nil ? AnnotationToolbarLayout.horizontalBarHeight : 0)
        }
    }

    // UIKit can finish moving navigation after the reader's last layout pass, including when
    // changing displays brings the navigation bar back to the top.
    func navigationBarDidLayout() {
        guard let activeLayout, toolbarInitialFrame == nil, !controller.view.isHidden else { return }

        let position = activeLayout.state.position
        let offsets = topOffsets(statusBarVisible: activeLayout.statusBarVisible)
        if position == .pinned && activeLayout.sharedBar != offsets.sharedBar {
            setConstraints(for: activeLayout.state, statusBarVisible: activeLayout.statusBarVisible)
            delegate.topDidChange(forToolbarState: activeLayout.state)
            return
        }
        let top = position == .pinned ? offsets.pinned : offsets.total
        guard activeLayout.top != top else { return }
        self.activeLayout?.top = top
        if rotation(for: position) == .horizontal {
            toolbarTop.constant = top + AnnotationToolbarLayout.horizontalBarPadding
        } else {
            delegate.setNeedsLayout()
        }
        delegate.topDidChange(forToolbarState: activeLayout.state)
    }

    private func topOffsets(statusBarVisible: Bool) -> (pinned: CGFloat, total: CGFloat, sharedBar: CGRect?) {
        let container = delegate.containerView
        let navigationController = controller.navigationController
        // The reader's own safe area can still include the navigation bar while it is being hidden.
        let safeTop: CGFloat
        if !statusBarVisible && UIDevice.current.userInterfaceIdiom == .pad {
            safeTop = 0
        } else if let root = navigationController?.viewIfLoaded ?? container.window {
            let point = CGPoint(x: 0, y: root.safeAreaInsets.top)
            safeTop = max(0, root.convert(point, to: container).y)
        } else {
            safeTop = 0
        }

        guard statusBarVisible, let navigationController else { return (safeTop, safeTop, nil) }
        let bar = navigationController.navigationBar
        var topBar: CGRect?
        if #available(iOS 27.1, *), let root = navigationController.viewIfLoaded {
            let region = UIView.LayoutRegion.bar(onEdge: UIRectEdge.top, extent: AnnotationToolbarLayout.horizontal.thickness)
            if pinnedSide != nil {
                // With side navigation the empty top bar can still have a nonzero origin.
                if bar.bounds.height == 0 {
                    return (safeTop, max(safeTop, root.edgeInsets(for: region).top), nil)
                }
            } else if safeTop >= AnnotationToolbarLayout.horizontal.thickness {
                topBar = root.convert(root.bounds.inset(by: root.edgeInsets(for: region)), to: container)
            }
        }
        let bottom = navigationController.isNavigationBarHidden ? nil : bar.convert(bar.bounds, to: container).maxY
        return Self.topOffsets(safeTop: safeTop, navigationBottom: bottom, navigationHeight: navigationBarHeight, topBar: topBar)
    }

    static func topOffsets(safeTop: CGFloat, navigationBottom: CGFloat?, navigationHeight: CGFloat, topBar: CGRect?) -> (pinned: CGFloat, total: CGFloat, sharedBar: CGRect?) {
        // Navigation and status items can share a row already included in the safe area.
        // The system region gives the capsule's frame, including its clearance from the top.
        if let topBar, !topBar.isEmpty, topBar.maxY <= safeTop {
            return (topBar.minY - AnnotationToolbarLayout.horizontalBarPadding, safeTop, topBar)
        }
        // When leaving Pinned, the navigation bar may still be offscreen until the animation starts.
        guard let navigationBottom, navigationBottom > safeTop else {
            return (safeTop, safeTop + navigationHeight, nil)
        }
        return (safeTop, navigationBottom, nil)
    }

    // MARK: - Actions

    func setLeadingView(view: AnnotationToolbarLeadingView?) {
        controller.setLeadingView(view: view)
    }

    func set(hidden: Bool, animated: Bool) {
        let state = State(position: delegate.toolbarState.position, visible: !hidden)
        delegate.toolbarState = state

        if hidden {
            hideAnnotationToolbar(newState: state, statusBarVisible: delegate.statusBarVisible, animated: animated)
        } else {
            showAnnotationToolbar(state: state, statusBarVisible: delegate.statusBarVisible, animated: animated)
        }
    }

    private func showAnnotationToolbar(state: State, statusBarVisible: Bool, animated: Bool) {
        controller.prepareForSizeChange()
        setConstraints(for: state, statusBarVisible: statusBarVisible)
        delegate.annotationToolbarWillChange(state: state, statusBarVisible: statusBarVisible)
        controller.view.isHidden = false
        delegate.layoutIfNeeded()
        controller.sizeDidChange()
        delegate.layoutIfNeeded()
        delegate.topDidChange(forToolbarState: state)

        delegate.hideSidebarIfNeeded(forPosition: state.position, isToolbarSmallerThanMinWidth: controller.availableWidth < AnnotationToolbarLayout.horizontal.minimumLength, animated: animated)

        let navigationBarHidden = !statusBarVisible || state.position == .pinned

        if !animated {
            controller.setContentVisible(true)
            delegate.setNavigationBar(hidden: navigationBarHidden, animated: false)
            delegate.setNavigationBar(alpha: navigationBarHidden ? 0 : 1)
            delegate.layoutIfNeeded()
            return
        }

        if !navigationBarHidden, delegate.isNavigationBarHidden {
            delegate.setNavigationBar(hidden: false, animated: false)
            delegate.setNavigationBar(alpha: 0)
        }

        UIView.animate(withDuration: 0.2, animations: { [weak self] in
            guard let self else { return }
            controller.setContentVisible(true)
            delegate.setNavigationBar(alpha: navigationBarHidden ? 0 : 1)
            delegate.layoutIfNeeded()
        }, completion: { [weak self] _ in
            guard let self, navigationBarHidden, isPresenting(state.position, statusBarVisible: statusBarVisible) else { return }
            delegate.setNavigationBar(hidden: true, animated: false)
        })
    }

    private func hideAnnotationToolbar(newState: State, statusBarVisible: Bool, animated: Bool) {
        cancelDrag()
        activeLayout = nil
        interfaceVisible = statusBarVisible
        delegate.annotationToolbarWillChange(state: newState, statusBarVisible: statusBarVisible)
        delegate.topDidChange(forToolbarState: newState)

        if !animated {
            delegate.layoutIfNeeded()
            controller.setContentVisible(false)
            controller.view.isHidden = true
            delegate.setNavigationBar(alpha: statusBarVisible ? 1 : 0)
            delegate.setNavigationBar(hidden: !statusBarVisible, animated: false)
            return
        }

        if statusBarVisible && delegate.isNavigationBarHidden {
            delegate.setNavigationBar(hidden: false, animated: false)
            delegate.setNavigationBar(alpha: 0)
        }

        UIView.animate(withDuration: 0.2, animations: { [weak self] in
            guard let self else { return }
            delegate.layoutIfNeeded()
            controller.setContentVisible(false)
            delegate.setNavigationBar(alpha: statusBarVisible ? 1 : 0)
        }, completion: { [weak self] _ in
            // Showing the toolbar again during the animation restores activeLayout.
            guard let self, activeLayout == nil else { return }
            controller.view.isHidden = true
            // Showing the interface during the animation brings navigation back.
            if !interfaceVisible {
                delegate.setNavigationBar(hidden: true, animated: false)
            }
        })
    }

    private func verticalPlacement(side position: State.Position, pinned: Bool, statusBarVisible: Bool) -> (top: CGFloat, side: CGFloat, availableHeight: CGFloat) {
        let bottom = delegate.verticalToolbarBottomLimit(for: position)
        if #available(iOS 27.1, *), pinned {
            // The navigation strip is outside the document's safe area, even with navigation hidden.
            let container = delegate.containerView
            let edge: NSDirectionalRectEdge = position == .leading ? .leading : .trailing
            let root = controller.navigationController?.viewIfLoaded ?? container
            let insets = root.directionalEdgeInsets(for: .bar(onEdge: edge, extent: AnnotationToolbarLayout.vertical.thickness))
            let side = position == .leading ? insets.leading : insets.trailing
            let top = max(insets.top, AnnotationToolbarLayout.compactInset)
            let limit = min(bottom, container.bounds.maxY - insets.bottom)
            return (top, side, max(0, limit - top))
        }
        let top = topOffsets(statusBarVisible: statusBarVisible).total
        let height = bottom - top
        let regular = AnnotationToolbarLayout.regularInset
        let regularLength = controller.regularVerticalLength(includingPlayback: !statusBarVisible)
        let inset = height >= regularLength + 2 * regular ? regular : AnnotationToolbarLayout.compactInset
        let safeArea = delegate.containerView.safeAreaInsets
        let additional = delegate.additionalToolbarInsets
        let edge = position == .leading ? max(safeArea.left, additional.leading) : max(safeArea.right, additional.trailing)
        let verticalInset = min(inset, max(0, (height - AnnotationToolbarLayout.vertical.minimumLength) / 2))
        return (top + verticalInset, edge + inset, max(0, height - 2 * verticalInset))
    }

    private func layoutVerticalToolbar(side position: State.Position, pinned: Bool, statusBarVisible: Bool) {
        let placement = verticalPlacement(side: position, pinned: pinned, statusBarVisible: statusBarVisible)
        let side: NSLayoutConstraint = position == .leading ? toolbarLeading : toolbarTrailing
        if side.constant != placement.side {
            side.constant = placement.side
        }
        if toolbarTop.constant != placement.top {
            toolbarTop.constant = placement.top
        }
        controller.availableHeight = placement.availableHeight
    }

    @available(iOS 26.0, *)
    private var windowCornerGuide: UILayoutGuide {
        // The reader's margins can still start below the navigation bar when entering Pinned.
        let container = delegate.containerView
        let root: UIView
        if let navigationView = controller.navigationController?.viewIfLoaded, container.isDescendant(of: navigationView) {
            root = navigationView
        } else {
            root = container
        }
        // On iPadOS 26, the toolbar can still overlap the window controls (traffic lights)
        // in windowed mode. This guide leaves room for them on iPadOS 27.
        return root.layoutGuide(for: .margins(cornerAdaptation: .horizontal))
    }

    private func setConstraints(for state: State, statusBarVisible: Bool) {
        activeLayout = nil
        // Interface visibility changes lay out the toolbar even while it's hidden.
        interfaceVisible = statusBarVisible
        NSLayoutConstraint.deactivate(horizontalConstraints)
        horizontalConstraints.removeAll()
        let offsets = topOffsets(statusBarVisible: statusBarVisible)
        let top = state.position == .pinned ? offsets.pinned : offsets.total
        if let side = state.position.side(pinnedTo: pinnedSide) {
            toolbarLeading.isActive = side == .leading
            toolbarTrailing.isActive = side == .trailing
            controller.set(rotation: .vertical)
            layoutVerticalToolbar(side: side, pinned: state.position == .pinned, statusBarVisible: statusBarVisible)
            dragHandleLongPressRecognizer.minimumPressDuration = 0.3
        } else {
            setupTopConstraints(isPinned: state.position == .pinned, statusBarVisible: statusBarVisible)
            dragHandleLongPressRecognizer.minimumPressDuration = 0
        }
        if state.visible {
            activeLayout = (state, statusBarVisible, top, offsets.sharedBar)
        }

        func setupTopConstraints(isPinned: Bool, statusBarVisible: Bool) {
            let trailing = max(0, delegate.additionalToolbarInsets.trailing)
            if #available(iOS 26.0, *) {
                toolbarLeading.isActive = false
                toolbarTrailing.isActive = false
                let container = delegate.containerView
                let margins = container.layoutMarginsGuide
                let start = controller.view.leadingAnchor.constraint(equalTo: margins.leadingAnchor)
                let end = margins.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: trailing)
                horizontalConstraints = [start, end]
                if let sidebarLeading {
                    start.priority = UILayoutPriority(999)
                    horizontalConstraints.append(controller.view.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: sidebarLeading))
                }
                if isPinned || !statusBarVisible {
                    let corners = windowCornerGuide
                    start.priority = UILayoutPriority(999)
                    end.priority = UILayoutPriority(999)
                    horizontalConstraints.append(contentsOf: [
                        controller.view.leadingAnchor.constraint(greaterThanOrEqualTo: corners.leadingAnchor),
                        corners.trailingAnchor.constraint(greaterThanOrEqualTo: controller.view.trailingAnchor)
                    ])
                    if isPinned, let frame = offsets.sharedBar {
                        horizontalConstraints.append(contentsOf: [
                            controller.view.leftAnchor.constraint(greaterThanOrEqualTo: container.leftAnchor, constant: frame.minX),
                            container.rightAnchor.constraint(greaterThanOrEqualTo: controller.view.rightAnchor, constant: container.bounds.maxX - frame.maxX)
                        ])
                    }
                }
                NSLayoutConstraint.activate(horizontalConstraints)
            } else {
                toolbarLeading.constant = max(0, delegate.additionalToolbarInsets.leading)
                toolbarTrailing.constant = trailing
                toolbarLeading.isActive = true
                toolbarTrailing.isActive = true
            }
            toolbarTop.constant = top + AnnotationToolbarLayout.horizontalBarPadding
            controller.set(rotation: .horizontal)
        }
    }

    func recalculateConstraints() {
        setConstraints(for: delegate.toolbarState, statusBarVisible: delegate.statusBarVisible)
    }

    // MARK: - Gesture recognizers

    private func isSwipe(fromVelocity velocity: CGPoint) -> Bool {
        return velocity.y <= -1500 || abs(velocity.x) >= 1500
    }

    private func didTapToolbar(recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            showPreviews()

        case .ended, .failed, .cancelled:
            // A simultaneous pan owns the previews until the drop finishes.
            if toolbarInitialFrame == nil && !previewFrames.isEmpty {
                hidePreviewsIfNeeded()
            }

        default:
            break
        }
    }

    private func cancelDrag() {
        if let frame = toolbarInitialFrame {
            toolbarInitialFrame = nil
            controller.view.frame = frame
        }
        hidePreviewsIfNeeded()
    }

    private func hidePreviewsIfNeeded() {
        guard !toolbarPreviewsOverlay.isHidden, toolbarPreviewsOverlay.alpha != 0 else { return }
        if let activeLayout, activeLayout.statusBarVisible, activeLayout.state.position != .pinned, delegate.isNavigationBarHidden {
            delegate.setNavigationBar(hidden: false, animated: false)
        }
        UIView.animate(withDuration: 0.2, animations: { [weak self] in
            guard let self else { return }
            delegate.setNavigationBar(alpha: delegate.isNavigationBarHidden ? 0 : 1)
            toolbarPreviewsOverlay.alpha = 0
        }, completion: { [weak self] _ in
            // Previews shown again during the animation are visible.
            guard let self, toolbarPreviewsOverlay.alpha == 0 else { return }
            toolbarPreviewsOverlay.isHidden = true
        })
    }

    /// Animation completions can run without finishing or after a newer change. They apply their end state only while the
    /// toolbar still has the layout they animated to, using this window's state rather than the shared preferences.
    private func isPresenting(_ position: State.Position, statusBarVisible: Bool) -> Bool {
        guard let activeLayout else { return false }
        return activeLayout.state.position == position && activeLayout.statusBarVisible == statusBarVisible
    }

    // The drop helpers are methods, not nested functions, so the animation callbacks don't hold the handler strongly.

    /// A drop that brings the navigation bar back shows it transparent first, so the move can fade it in.
    private func showNavigationBarForFadeInIfNeeded(navigationBarHidden: Bool) {
        guard !navigationBarHidden && delegate.isNavigationBarHidden else { return }
        delegate.setNavigationBar(hidden: false, animated: false)
        delegate.setNavigationBar(alpha: 0)
    }

    /// Animates a drop to its end state. `layout` moves the toolbar into place while the previews fade out and the
    /// navigation bar and document controls fade to the new interface visibility.
    private func animateMove(
        to position: State.Position,
        duration: TimeInterval,
        velocity: CGFloat,
        options: UIView.AnimationOptions = [],
        statusBarVisible: Bool,
        navigationBarHidden: Bool,
        layout: @escaping () -> Void
    ) {
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: velocity, options: options, animations: { [weak self] in
            guard let self else { return }
            layout()
            toolbarPreviewsOverlay.alpha = 0
            delegate.setNavigationBar(alpha: navigationBarHidden ? 0 : 1)
            delegate.setDocumentInterface(hidden: !statusBarVisible)
            delegate.updateStatusBar()
        }, completion: { [weak self] _ in
            self?.finishMove(to: position, statusBarVisible: statusBarVisible, navigationBarHidden: navigationBarHidden)
        })
    }

    private func finishMove(to position: State.Position, statusBarVisible: Bool, navigationBarHidden: Bool) {
        // A new drag can show the previews again before the drop finishes.
        if toolbarPreviewsOverlay.alpha == 0 {
            toolbarPreviewsOverlay.isHidden = true
        }
        if navigationBarHidden && isPresenting(position, statusBarVisible: statusBarVisible) {
            delegate.setNavigationBar(hidden: true, animated: false)
        }
    }

    private func toolbarDidPan(recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            toolbarInitialFrame = controller.view.frame
            if previewFrames.isEmpty || toolbarPreviewsOverlay.isHidden || toolbarPreviewsOverlay.alpha == 0 {
                updatePreviewFrames()
            }

        case .changed:
            guard let originalFrame = toolbarInitialFrame else { return }
            let translation = recognizer.translation(in: controller.view)
            let location = recognizer.location(in: delegate.containerView)
            controller.view.frame = originalFrame.offsetBy(dx: translation.x, dy: translation.y)

            if let activeLayout {
                showPreviewsOnDragIfNeeded(translation: translation, velocity: recognizer.velocity(in: delegate.containerView), currentPosition: activeLayout.state.position)
            }

            if !toolbarPreviewsOverlay.isHidden {
                setHighlightSelected(at: dropPosition(at: location, velocity: .zero))
            }

        case .cancelled, .failed:
            cancelDrag()

        case .ended:
            guard toolbarInitialFrame != nil else { return }
            let velocity = recognizer.velocity(in: delegate.containerView)
            let location = recognizer.location(in: delegate.containerView)
            let oldPosition = delegate.toolbarState.position
            let position = dropPosition(at: location, velocity: velocity) ?? oldPosition
            previewFrames.removeAll(keepingCapacity: true)
            // Hiding the sidebar during the move can immediately recalculate constraints from toolbarState.
            delegate.toolbarState = State(position: position, visible: true)

            if position == .top && oldPosition == .pinned {
                delegate.statusBarVisible = true
            }
            set(toolbarPosition: position, oldPosition: oldPosition, velocity: velocity, statusBarVisible: delegate.statusBarVisible)
            toolbarInitialFrame = nil

        default:
            break
        }

        func showPreviewsOnDragIfNeeded(translation: CGPoint, velocity: CGPoint, currentPosition: State.Position) {
            guard toolbarPreviewsOverlay.isHidden || toolbarPreviewsOverlay.alpha == 0 else { return }

            let distance = sqrt((translation.x * translation.x) + (translation.y * translation.y))
            let distanceThreshold: CGFloat = rotation(for: currentPosition) == .horizontal ? 0 : 70

            guard distance > distanceThreshold && !isSwipe(fromVelocity: velocity) else { return }

            showPreviews()
        }

        func set(toolbarPosition newPosition: State.Position, oldPosition: State.Position, velocity velocityPoint: CGPoint, statusBarVisible: Bool) {
            // Moving from Pinned to Top shows the interface.
            interfaceVisible = statusBarVisible
            let navigationBarHidden = newPosition == .pinned || !statusBarVisible

            if newPosition == oldPosition {
                // Position didn't change, move to initial frame
                let frame = toolbarInitialFrame ?? CGRect()
                let velocity = velocity(from: velocityPoint, newPosition: newPosition)
                showNavigationBarForFadeInIfNeeded(navigationBarHidden: navigationBarHidden)
                animateMove(to: newPosition, duration: 0.5, velocity: velocity, options: [.curveEaseOut], statusBarVisible: statusBarVisible, navigationBarHidden: navigationBarHidden) { [weak self] in
                    self?.controller.view.frame = frame
                }
            } else if rotation(for: newPosition) == rotation(for: oldPosition) {
                // Move from side to side or vertically
                let velocity = velocity(from: velocityPoint, newPosition: newPosition)
                showNavigationBarForFadeInIfNeeded(navigationBarHidden: navigationBarHidden)
                let newState = State(position: newPosition, visible: true)
                setConstraints(for: newState, statusBarVisible: statusBarVisible)
                delegate.annotationToolbarWillChange(state: newState, statusBarVisible: statusBarVisible)
                delegate.topDidChange(forToolbarState: newState)
                delegate.setNeedsLayout()

                delegate.hideSidebarIfNeeded(forPosition: newPosition, isToolbarSmallerThanMinWidth: controller.availableWidth < AnnotationToolbarLayout.horizontal.minimumLength, animated: true)

                animateMove(to: newPosition, duration: 0.3, velocity: velocity, statusBarVisible: statusBarVisible, navigationBarHidden: navigationBarHidden) { [weak self] in
                    self?.delegate.layoutIfNeeded()
                }
            } else {
                let velocity = velocity(from: velocityPoint, newPosition: newPosition)
                UIView.animate(withDuration: 0.1, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: velocity, options: [], animations: { [weak self] in
                    guard let self else { return }
                    let newFrame = controller.view.frame.offsetBy(dx: velocityPoint.x / 10, dy: velocityPoint.y / 10)
                    controller.view.frame = newFrame
                    controller.setContentVisible(false)
                }, completion: { [weak self] _ in
                    // Finish the move even if the animation was interrupted, unless the toolbar was closed meanwhile.
                    guard let self, activeLayout != nil else { return }
                    // The interface can be shown or hidden during the first animation.
                    let currentInterfaceVisible = interfaceVisible
                    let currentNavigationBarHidden = newPosition == .pinned || !currentInterfaceVisible

                    showNavigationBarForFadeInIfNeeded(navigationBarHidden: currentNavigationBarHidden)
                    controller.prepareForSizeChange()
                    let newState = State(position: newPosition, visible: true)
                    setConstraints(for: newState, statusBarVisible: currentInterfaceVisible)
                    delegate.annotationToolbarWillChange(state: newState, statusBarVisible: currentInterfaceVisible)
                    delegate.layoutIfNeeded()
                    controller.sizeDidChange()
                    delegate.layoutIfNeeded()
                    delegate.topDidChange(forToolbarState: newState)

                    delegate.hideSidebarIfNeeded(forPosition: newPosition, isToolbarSmallerThanMinWidth: controller.availableWidth < AnnotationToolbarLayout.horizontal.minimumLength, animated: true)

                    animateMove(to: newPosition, duration: 0.3, velocity: velocity, statusBarVisible: currentInterfaceVisible, navigationBarHidden: currentNavigationBarHidden) { [weak self] in
                        guard let self else { return }
                        controller.setContentVisible(true)
                        delegate.layoutIfNeeded()
                    }
                })
            }

            func velocity(from panVelocity: CGPoint, newPosition: State.Position) -> CGFloat {
                let currentPosition: CGFloat
                let endPosition: CGFloat
                let velocity: CGFloat

                if let side = newPosition.side(pinnedTo: pinnedSide) {
                    velocity = panVelocity.x
                    currentPosition = side == .leading ? controller.view.frame.minX : controller.view.frame.maxX
                    endPosition = side == .leading ? 0 : delegate.containerView.bounds.width
                } else {
                    velocity = panVelocity.y
                    currentPosition = controller.view.frame.minY
                    endPosition = delegate.containerView.safeAreaInsets.top
                }

                let distance = abs(endPosition - currentPosition)
                return distance > 0 ? abs(velocity) / distance : 0
            }
        }
    }

    // MARK: - Previews

    private func showPreviews() {
        guard let activeLayout else { return }
        if toolbarInitialFrame == nil {
            updatePreviewFrames()
        }
        guard !previewFrames.isEmpty else { return }

        // Keep the outlines fixed as the highlight moves.
        let outlines = Self.previewOutlines(for: previewFrames, pinnedSide: pinnedSide)
        for (position, preview) in previews {
            guard let frame = outlines[position] else {
                preview.isHidden = true
                continue
            }
            preview.isHidden = frame.isEmpty
            preview.frame = frame
        }
        setHighlightSelected(at: activeLayout.state.position)
        // Fading UINavigationBar leaves its vertical items visible over the Pinned destination.
        if pinnedSide != nil && !delegate.isNavigationBarHidden {
            delegate.setNavigationBar(hidden: true, animated: false)
        }
        toolbarPreviewsOverlay.alpha = 0
        toolbarPreviewsOverlay.isHidden = false

        UIView.animate(withDuration: 0.2, animations: { [weak self] in
            guard let self else { return }
            toolbarPreviewsOverlay.alpha = 1
            delegate.setNavigationBar(alpha: 0)
        })
    }

    /// The outlines drawn for the drop frames. Top represents the document's upper edge, so the side outlines start below
    /// it (or below a horizontal Pinned), and a horizontal Pinned outline ends above Top.
    static func previewOutlines(for frames: [State.Position: CGRect], pinnedSide: State.Position?) -> [State.Position: CGRect] {
        var outlines = frames
        for (position, frame) in frames {
            switch position {
            case .leading, .trailing:
                guard let above = frames[.top] ?? (pinnedSide == nil ? frames[.pinned] : nil) else { continue }
                let y = max(frame.minY, above.maxY + AnnotationToolbarLayout.compactInset)
                outlines[position] = CGRect(x: frame.minX, y: y, width: frame.width, height: max(0, frame.maxY - y))

            case .pinned:
                guard pinnedSide == nil, let top = frames[.top] else { continue }
                outlines[position]?.size.height = min(frame.height, top.minY - AnnotationToolbarLayout.horizontalBarPadding - frame.minY)

            case .top:
                break
            }
        }
        return outlines
    }

    private func updatePreviewFrames() {
        previewFrames.removeAll(keepingCapacity: true)
        highlightedPosition = nil
        guard let activeLayout else { return }
        let container = delegate.containerView
        let statusBarVisible = activeLayout.statusBarVisible
        let current = activeLayout.state.position
        let insets = delegate.additionalToolbarInsets
        let pinnedSide = self.pinnedSide
        if horizontalSpace >= AnnotationToolbarLayout.horizontal.minimumLength {
            if pinnedSide == nil && (current != .top || statusBarVisible) {
                previewFrames[.pinned] = horizontalFrame(pinned: true, interfaceVisible: statusBarVisible)
            }
            // Moving from Pinned to Top also brings back the navigation bar.
            if var top = horizontalFrame(pinned: false, interfaceVisible: statusBarVisible || current == .pinned) {
                // Both bars can occupy the same space with the interface hidden. Keep separate drop rows.
                if let pinned = previewFrames[.pinned], top.minY < pinned.midY {
                    top.origin.y = pinned.maxY + AnnotationToolbarLayout.horizontalBarPadding
                }
                previewFrames[.top] = top
            }
        }

        for position in State.Position.allCases {
            guard let side = position.side(pinnedTo: pinnedSide) else { continue }
            let placement = verticalPlacement(side: side, pinned: position == .pinned, statusBarVisible: statusBarVisible)
            guard placement.availableHeight >= AnnotationToolbarLayout.vertical.minimumLength else { continue }
            let width = AnnotationToolbarLayout.vertical.thickness
            let x = side == .leading ? placement.side : container.bounds.width - placement.side - width
            let height = controller.fittedVerticalLength(availableHeight: placement.availableHeight, includingPlayback: !statusBarVisible || position == .pinned)
            previewFrames[position] = CGRect(x: x, y: placement.top, width: width, height: height)
        }

        func horizontalFrame(pinned: Bool, interfaceVisible: Bool) -> CGRect? {
            // Pinning closes the sidebar. Top keeps the document's current width.
            let leading = pinned ? 0 : max(0, insets.leading)
            let trailing = pinned ? 0 : max(0, insets.trailing)
            var left = leading
            var right = container.bounds.width - trailing
            if #available(iOS 26.0, *) {
                (left, right) = horizontalSpan(besideSidebar: !pinned)
                if pinned || !interfaceVisible {
                    let guide = windowCornerGuide
                    if let root = guide.owningView, !guide.layoutFrame.isEmpty {
                        let corners = root.convert(guide.layoutFrame, to: container)
                        left = max(left, corners.minX)
                        right = min(right, corners.maxX)
                    }
                }
            }
            let offsets = topOffsets(statusBarVisible: interfaceVisible)
            if pinned, let frame = offsets.sharedBar {
                left = max(left, frame.minX)
                right = min(right, frame.maxX)
            }
            guard right - left >= AnnotationToolbarLayout.horizontal.minimumLength else { return nil }
            let top = (pinned ? offsets.pinned : offsets.total) + AnnotationToolbarLayout.horizontalBarPadding
            return CGRect(x: left, y: top, width: right - left, height: AnnotationToolbarLayout.horizontal.thickness)
        }
    }

    private func setHighlightSelected(at position: State.Position?) {
        guard position != highlightedPosition else { return }
        highlightedPosition = position
        for (target, preview) in previews where !preview.isHidden {
            let selected = target == position
            preview.backgroundColor = selected ? previewSelectedBackgroundColor : previewBackgroundColor
            preview.dashColor = selected ? previewSelectedDashColor : previewDashColor
        }
    }

    private func dropPosition(at point: CGPoint, velocity: CGPoint) -> State.Position? {
        let insets = delegate.additionalToolbarInsets
        let document = delegate.containerView.bounds.inset(by: UIEdgeInsets(top: 0, left: insets.leading, bottom: 0, right: insets.trailing))
        return Self.dropPosition(at: point, swipe: isSwipe(fromVelocity: velocity) ? velocity : nil, document: document, frames: previewFrames, pinnedSide: pinnedSide)
    }

    static func dropPosition(at point: CGPoint, swipe: CGPoint?, document: CGRect, frames: [State.Position: CGRect], pinnedSide: State.Position? = nil) -> State.Position? {
        if let swipe {
            let target: State.Position
            if abs(swipe.y) > abs(swipe.x) {
                target = .top
            } else {
                target = swipe.x < 0 ? .leading : .trailing
            }
            return frames[target] == nil ? nil : target
        }

        if let pinnedSide, let pinned = frames[.pinned] {
            // The outer strip replaces navigation. Keep the adjacent document side available.
            if pinnedSide == .leading {
                let boundary = frames[.leading].map({ (pinned.maxX + $0.minX) / 2 }) ?? pinned.maxX
                if point.x < boundary { return .pinned }
            } else {
                let boundary = frames[.trailing].map({ (pinned.minX + $0.maxX) / 2 }) ?? pinned.minX
                if point.x > boundary { return .pinned }
            }
        } else if let pinned = frames[.pinned] {
            let boundary = frames[.top].map({ (pinned.maxY + $0.minY) / 2 }) ?? pinned.maxY
            if point.y < boundary { return .pinned }
        }
        if let top = frames[.top] {
            if point.y < top.maxY {
                return .top
            }
            // Keep the generous central drop area below Top and the full lower half for side drops.
            if point.y < top.maxY + 150 && point.x > document.minX + 150 && point.x < document.maxX - 150 {
                return .top
            }
        }

        let side: State.Position = point.x > document.midX ? .trailing : .leading
        return frames[side] == nil ? nil : side
    }
}

extension AnnotationToolbarHandler: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let longPressRecognizer = gestureRecognizer as? UILongPressGestureRecognizer else { return true }

        let location = longPressRecognizer.location(in: controller.view)
        return controller.isOverDragHandle(location)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }
}
