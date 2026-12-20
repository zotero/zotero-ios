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
    var isCompactWidth: Bool { get }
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
        enum Position: Int, Codable, Equatable {
            case leading = 0
            case trailing = 1
            case top = 2
            case pinned = 3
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
    private var activeLayout: (state: State, statusBarVisible: Bool)?
    weak var dragHandleLongPressRecognizer: UILongPressGestureRecognizer!
    private weak var toolbarPreviewsOverlay: UIView!
    private var toolbarPreviewsOverlayLeading: NSLayoutConstraint!
    private var toolbarPreviewsOverlayTrailing: NSLayoutConstraint!
    private weak var toolbarPinnedPreview: DashedView!
    private weak var toolbarPinnedPreviewHeight: NSLayoutConstraint!
    private weak var inbetweenTopDashedView: DashedView!
    private weak var toolbarTopPreview: DashedView!
    private weak var toolbarLeadingPreview: DashedView!
    private weak var toolbarLeadingPreviewHeight: NSLayoutConstraint!
    private weak var toolbarTrailingPreview: DashedView!
    private weak var toolbarTrailingPreviewHeight: NSLayoutConstraint!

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

        func setupController() {
            controller.view.translatesAutoresizingMaskIntoConstraints = false
            controller.view.setContentHuggingPriority(.required, for: .horizontal)
            controller.view.setContentHuggingPriority(.required, for: .vertical)
        }

        func createViewsWithConstraints() {
            let containerView = delegate.containerView
            let toolbarView = controller.view!

            let previewsOverlay = UIView()
            previewsOverlay.translatesAutoresizingMaskIntoConstraints = false
            previewsOverlay.backgroundColor = .clear
            previewsOverlay.isHidden = true

            let pinnedPreview = DashedView(type: .partialStraight(sides: [.left, .right, .top]))
            let inbetweenTopDash = DashedView(type: .partialStraight(sides: .bottom))
            let topPreview = DashedView(type: .partialStraight(sides: [.left, .right, .bottom]))
            let leadingPreview = DashedView(type: .rounded(cornerRadius: 8))
            leadingPreview.translatesAutoresizingMaskIntoConstraints = false
            let trailingPreview = DashedView(type: .rounded(cornerRadius: 8))
            trailingPreview.translatesAutoresizingMaskIntoConstraints = false
            [pinnedPreview, inbetweenTopDash, topPreview, leadingPreview, trailingPreview].forEach({ setup(toolbarPositionView: $0) })

            let topPreviewContainer = UIStackView(arrangedSubviews: [pinnedPreview, inbetweenTopDash, topPreview])
            topPreviewContainer.translatesAutoresizingMaskIntoConstraints = false
            topPreviewContainer.axis = .vertical

            containerView.insertSubview(previewsOverlay, belowSubview: toolbarView)
            previewsOverlay.addSubview(topPreviewContainer)
            previewsOverlay.addSubview(leadingPreview)
            previewsOverlay.addSubview(trailingPreview)

            toolbarLeading = toolbarView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor)
            toolbarTrailing = containerView.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor)
            toolbarTop = toolbarView.topAnchor.constraint(equalTo: containerView.topAnchor)
            toolbarPreviewsOverlayLeading = previewsOverlay.leadingAnchor.constraint(equalTo: containerView.leadingAnchor)
            toolbarPreviewsOverlayTrailing = containerView.trailingAnchor.constraint(equalTo: previewsOverlay.trailingAnchor)
            let pinnedPreviewHeight = pinnedPreview.heightAnchor.constraint(equalToConstant: AnnotationToolbarLayout.horizontal.thickness)
            let leadingPreviewHeight = leadingPreview.heightAnchor.constraint(equalToConstant: 50)
            let trailingPreviewHeight = trailingPreview.heightAnchor.constraint(equalToConstant: 50)

            NSLayoutConstraint.activate([
                // Toolbar
                toolbarTop,
                toolbarLeading,
                // Previews overlay
                previewsOverlay.topAnchor.constraint(equalTo: containerView.topAnchor),
                previewsOverlay.bottomAnchor.constraint(equalTo: containerView.safeAreaLayoutGuide.bottomAnchor),
                toolbarPreviewsOverlayLeading,
                toolbarPreviewsOverlayTrailing,
                // Top previews container
                topPreviewContainer.topAnchor.constraint(equalTo: previewsOverlay.topAnchor),
                topPreviewContainer.leadingAnchor.constraint(equalTo: previewsOverlay.leadingAnchor),
                previewsOverlay.trailingAnchor.constraint(equalTo: topPreviewContainer.trailingAnchor),
                // Pinned preview
                pinnedPreviewHeight,
                // In between top dash
                inbetweenTopDash.heightAnchor.constraint(equalToConstant: 2 / UIScreen.main.scale),
                // Top preview
                topPreview.heightAnchor.constraint(equalToConstant: AnnotationToolbarLayout.horizontal.thickness),
                // Leading preview
                leadingPreview.topAnchor.constraint(equalTo: topPreviewContainer.bottomAnchor, constant: AnnotationToolbarLayout.compactInset),
                leadingPreview.leadingAnchor.constraint(equalTo: previewsOverlay.safeAreaLayoutGuide.leadingAnchor, constant: AnnotationToolbarLayout.regularInset),
                leadingPreview.widthAnchor.constraint(equalToConstant: AnnotationToolbarLayout.vertical.thickness),
                leadingPreviewHeight,
                // Trailing preview
                trailingPreview.topAnchor.constraint(equalTo: topPreviewContainer.bottomAnchor, constant: AnnotationToolbarLayout.compactInset),
                previewsOverlay.safeAreaLayoutGuide.trailingAnchor.constraint(equalTo: trailingPreview.trailingAnchor, constant: AnnotationToolbarLayout.regularInset),
                trailingPreview.widthAnchor.constraint(equalToConstant: AnnotationToolbarLayout.vertical.thickness),
                trailingPreviewHeight
            ])

            toolbarPreviewsOverlay = previewsOverlay
            toolbarTopPreview = topPreview
            toolbarPinnedPreview = pinnedPreview
            toolbarPinnedPreviewHeight = pinnedPreviewHeight
            inbetweenTopDashedView = inbetweenTopDash
            toolbarLeadingPreview = leadingPreview
            toolbarLeadingPreviewHeight = leadingPreviewHeight
            toolbarTrailingPreview = trailingPreview
            toolbarTrailingPreviewHeight = trailingPreviewHeight

            func setup(toolbarPositionView view: DashedView) {
                view.backgroundColor = previewBackgroundColor
                view.dashColor = previewDashColor
                view.layer.masksToBounds = true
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

    func performInitialLayout() {
        var rotation: AnnotationToolbarViewController.Rotation
        switch delegate.toolbarState.position {
        case .leading, .trailing:
            rotation = .vertical

        case .top, .pinned:
            rotation = .horizontal
        }
        controller.set(rotation: rotation)
        delegate.layoutIfNeeded()
    }
    
    func viewIsAppearing(editingEnabled: Bool) {
        let state = delegate.toolbarState
        let statusBarVisible = delegate.statusBarVisible
        setConstraints(for: state, statusBarVisible: statusBarVisible)
        delegate.topDidChange(forToolbarState: state)
        setAnnotationToolbarHandleMinimumLongPressDuration(forPosition: state.position)
        if state.visible && editingEnabled {
            showAnnotationToolbar(state: state, statusBarVisible: statusBarVisible, animated: false)
        } else {
            hideAnnotationToolbar(newState: state, statusBarVisible: statusBarVisible, animated: false)
        }
    }

    func viewWillTransitionToNewSize() {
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
        switch activeLayout.state.position {
        case .leading, .trailing:
            layoutVerticalToolbar(position: activeLayout.state.position, statusBarVisible: activeLayout.statusBarVisible)

        case .top:
            if horizontalSpace < AnnotationToolbarLayout.horizontal.minimumLength {
                controller.delegate?.closeAnnotationToolbar()
            }

        case .pinned:
            break
        }
    }

    private var horizontalSpace: CGFloat {
        let container = delegate.containerView
        let insets = delegate.additionalToolbarInsets
        if #available(iOS 26.0, *) {
            return container.layoutMarginsGuide.layoutFrame.width - max(0, insets.leading) - max(0, insets.trailing)
        } else {
            return container.bounds.width - max(container.safeAreaInsets.left, insets.leading) - max(container.safeAreaInsets.right, insets.trailing)
        }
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
            return offsets.safeTop + AnnotationToolbarLayout.horizontalBarHeight
        }
    }

    // UIKit can move the bar without another layout pass in the reader when the window shrinks.
    func navigationBarDidLayout() {
        guard let activeLayout, toolbarInitialFrame == nil, !controller.view.isHidden else { return }

        guard activeLayout.state.position == .top || activeLayout.state.position == .pinned else { return }
        let top = horizontalToolbarTop(isPinned: activeLayout.state.position == .pinned, statusBarVisible: activeLayout.statusBarVisible)
        guard toolbarTop.constant != top else { return }
        toolbarTop.constant = top
        delegate.topDidChange(forToolbarState: activeLayout.state)
    }

    private func horizontalToolbarTop(isPinned: Bool, statusBarVisible: Bool) -> CGFloat {
        let offsets = topOffsets(statusBarVisible: statusBarVisible)
        return (isPinned ? offsets.safeTop : offsets.total) + AnnotationToolbarLayout.horizontalBarPadding
    }

    private func topOffsets(statusBarVisible: Bool) -> (safeTop: CGFloat, total: CGFloat) {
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

        guard statusBarVisible, let navigationController else { return (safeTop, safeTop) }
        let bar = navigationController.navigationBar
        let bottom = bar.convert(bar.bounds, to: container).maxY
        // When leaving Pinned, the navigation bar may still be offscreen until the animation starts.
        if navigationController.isNavigationBarHidden || bottom <= safeTop {
            return (safeTop, safeTop + navigationBarHeight)
        }
        return (safeTop, bottom)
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
        }, completion: { [weak self] finished in
            guard let self, finished, navigationBarHidden else { return }
            delegate.setNavigationBar(hidden: true, animated: false)
        })
    }

    private func hideAnnotationToolbar(newState: State, statusBarVisible: Bool, animated: Bool) {
        activeLayout = nil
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
        }, completion: { [weak self] finished in
            guard let self, finished else { return }
            controller.view.isHidden = true
            if !statusBarVisible {
                delegate.setNavigationBar(hidden: true, animated: false)
            }
        })
    }

    private func layoutVerticalToolbar(position: State.Position, statusBarVisible: Bool) {
        let top = topOffsets(statusBarVisible: statusBarVisible).total
        let height = delegate.verticalToolbarBottomLimit(for: position) - top
        let regular = AnnotationToolbarLayout.regularInset
        let inset = height >= controller.regularVerticalLength + 2 * regular ? regular : AnnotationToolbarLayout.compactInset
        let safeArea = delegate.containerView.safeAreaInsets
        let additional = delegate.additionalToolbarInsets
        let edge = position == .leading ? max(safeArea.left, additional.leading) : max(safeArea.right, additional.trailing)
        let side: NSLayoutConstraint = position == .leading ? toolbarLeading : toolbarTrailing
        if side.constant != inset + edge {
            side.constant = inset + edge
        }
        let verticalInset = min(inset, max(0, (height - AnnotationToolbarLayout.vertical.minimumLength) / 2))
        if toolbarTop.constant != verticalInset + top {
            toolbarTop.constant = verticalInset + top
        }
        controller.availableHeight = max(0, height - 2 * verticalInset)
    }

    private func setConstraints(for state: State, statusBarVisible: Bool) {
        activeLayout = nil
        NSLayoutConstraint.deactivate(horizontalConstraints)
        horizontalConstraints.removeAll()
        switch state.position {
        case .leading, .trailing:
            toolbarLeading.isActive = state.position == .leading
            toolbarTrailing.isActive = state.position == .trailing
            controller.set(rotation: .vertical)
            layoutVerticalToolbar(position: state.position, statusBarVisible: statusBarVisible)

        case .top, .pinned:
            setupTopConstraints(isPinned: state.position == .pinned, statusBarVisible: statusBarVisible)
        }
        if state.visible {
            activeLayout = (state, statusBarVisible)
        }
        toolbarPreviewsOverlayLeading.constant = delegate.additionalToolbarInsets.leading
        toolbarPreviewsOverlayTrailing.constant = delegate.additionalToolbarInsets.trailing

        func setupTopConstraints(isPinned: Bool, statusBarVisible: Bool) {
            let leading = max(0, delegate.additionalToolbarInsets.leading)
            let trailing = max(0, delegate.additionalToolbarInsets.trailing)
            if #available(iOS 26.0, *) {
                toolbarLeading.isActive = false
                toolbarTrailing.isActive = false
                let container = delegate.containerView
                let margins = container.layoutMarginsGuide
                let start = controller.view.leadingAnchor.constraint(equalTo: margins.leadingAnchor, constant: leading)
                let end = margins.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: trailing)
                horizontalConstraints = [start, end]
                if isPinned || !statusBarVisible {
                    // The reader's margins can still start below the navigation bar when entering Pinned.
                    // Ask its enclosing navigation controller about the window controls at the top of the window.
                    let root: UIView
                    if let navigationView = controller.navigationController?.viewIfLoaded, container.isDescendant(of: navigationView) {
                        root = navigationView
                    } else {
                        root = container
                    }
                    // On iPadOS 26, the toolbar can still overlap the window controls (traffic lights)
                    // in windowed mode. This guide leaves room for them on iPadOS 27.
                    let corners = root.layoutGuide(for: .margins(cornerAdaptation: .horizontal))
                    start.priority = UILayoutPriority(999)
                    end.priority = UILayoutPriority(999)
                    horizontalConstraints.append(contentsOf: [
                        controller.view.leadingAnchor.constraint(greaterThanOrEqualTo: corners.leadingAnchor),
                        corners.trailingAnchor.constraint(greaterThanOrEqualTo: controller.view.trailingAnchor)
                    ])
                }
                NSLayoutConstraint.activate(horizontalConstraints)
            } else {
                toolbarLeading.constant = leading
                toolbarTrailing.constant = trailing
                toolbarLeading.isActive = true
                toolbarTrailing.isActive = true
            }
            toolbarTop.constant = horizontalToolbarTop(isPinned: isPinned, statusBarVisible: statusBarVisible)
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
            setHighlightSelected(at: delegate.toolbarState.position)
            showPreviews()

        case .ended, .failed:
            hidePreviewsIfNeeded()

        default:
            break
        }

        func hidePreviewsIfNeeded() {
            guard toolbarPreviewsOverlay.alpha == 1 else { return }

            UIView.animate(withDuration: 0.2, animations: { [weak self] in
                guard let self else { return }
                delegate.setNavigationBar(alpha: 1)
                toolbarPreviewsOverlay.alpha = 0
            }, completion: { [weak self] finished in
                guard let self, finished else { return }
                toolbarPreviewsOverlay.isHidden = true
            })
        }
    }

    private func toolbarDidPan(recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            toolbarInitialFrame = controller.view.frame

        case .changed:
            guard let originalFrame = toolbarInitialFrame else { return }
            let translation = recognizer.translation(in: controller.view)
            let location = recognizer.location(in: delegate.containerView)
            let position = position(
                fromTouch: location,
                containerView: delegate.containerView,
                additionalInsets: delegate.additionalToolbarInsets,
                velocity: CGPoint()
            )

            controller.view.frame = originalFrame.offsetBy(dx: translation.x, dy: translation.y)

            showPreviewsOnDragIfNeeded(translation: translation, velocity: recognizer.velocity(in: delegate.containerView), currentPosition: delegate.toolbarState.position)

            if !toolbarPreviewsOverlay.isHidden {
                setHighlightSelected(at: position)
            }

        case .ended, .failed:
            let velocity = recognizer.velocity(in: delegate.containerView)
            let location = recognizer.location(in: delegate.containerView)
            let position = position(
                fromTouch: location,
                containerView: delegate.containerView,
                additionalInsets: delegate.additionalToolbarInsets,
                velocity: velocity
            )
            let oldPosition = delegate.toolbarState.position
            // Hiding the sidebar during the move can immediately recalculate constraints from toolbarState.
            delegate.toolbarState = State(position: position, visible: true)

            if position == .top && oldPosition == .pinned {
                delegate.statusBarVisible = true
            }
            set(toolbarPosition: position, oldPosition: oldPosition, velocity: velocity, statusBarVisible: delegate.statusBarVisible)
            setAnnotationToolbarHandleMinimumLongPressDuration(forPosition: position)
            toolbarInitialFrame = nil

        default:
            break
        }

        /// Return new position for given touch point and velocity of toolbar. The user can pan up/left/right to move the toolbar. If velocity > 1500, it's considered a swipe and the toolbar is moved
        /// in swipe direction. Otherwise the toolbar is pinned to closest point from touch.
        func position(fromTouch point: CGPoint, containerView: UIView, additionalInsets: NSDirectionalEdgeInsets, velocity: CGPoint) -> State.Position {
            let xMin = additionalInsets.leading
            let xMax = containerView.frame.size.width - additionalInsets.leading - additionalInsets.trailing
            let xPos = point.x - xMin
            guard horizontalSpace >= AnnotationToolbarLayout.horizontal.minimumLength else {
                return xPos > xMax / 2 ? .trailing : .leading
            }
            if isSwipe(fromVelocity: velocity) {
                // Move in direction of swipe
                if abs(velocity.y) > abs(velocity.x) {
                    return .top
                }
                return velocity.x < 0 ? .leading : .trailing
            }

            let topViewBottomRightPoint = toolbarTopPreview.convert(CGPoint(x: toolbarTopPreview.bounds.maxX, y: toolbarTopPreview.bounds.maxY), to: containerView)

            if point.y < topViewBottomRightPoint.y {
                let pinnedViewBottomRightPoint = toolbarPinnedPreview.convert(CGPoint(x: toolbarPinnedPreview.frame.maxX, y: toolbarPinnedPreview.frame.maxY), to: containerView)
                return point.y < pinnedViewBottomRightPoint.y ? .pinned : .top
            }

            if point.y < (topViewBottomRightPoint.y + 150) {
                if xPos > 150 && xPos < (xMax - 150) {
                    return .top
                }
                return xPos <= 150 ? .leading : .trailing
            }

            return xPos > xMax / 2 ? .trailing : .leading
        }

        func showPreviewsOnDragIfNeeded(translation: CGPoint, velocity: CGPoint, currentPosition: State.Position) {
            guard toolbarPreviewsOverlay.isHidden else { return }

            let distance = sqrt((translation.x * translation.x) + (translation.y * translation.y))
            let distanceThreshold: CGFloat = (currentPosition == .pinned || currentPosition == .top) ? 0 : 70

            guard distance > distanceThreshold && !isSwipe(fromVelocity: velocity) else { return }

            showPreviews()
        }

        func set(toolbarPosition newPosition: State.Position, oldPosition: State.Position, velocity velocityPoint: CGPoint, statusBarVisible: Bool) {
            let navigationBarHidden = newPosition == .pinned || !statusBarVisible

            switch (newPosition, oldPosition) {
            case (.leading, .leading), (.trailing, .trailing), (.top, .top), (.pinned, .pinned):
                // Position didn't change, move to initial frame
                let frame = toolbarInitialFrame ?? CGRect()
                let velocity = velocity(from: velocityPoint, newPosition: newPosition)

                if !navigationBarHidden && delegate.isNavigationBarHidden {
                    delegate.setNavigationBar(hidden: false, animated: false)
                    delegate.setNavigationBar(alpha: 0)
                }

                UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: velocity, options: [.curveEaseOut], animations: { [weak self] in
                    guard let self else { return }
                    toolbarPreviewsOverlay.alpha = 0
                    controller.view.frame = frame
                    delegate.setNavigationBar(alpha: navigationBarHidden ? 0 : 1)
                    delegate.setDocumentInterface(hidden: !statusBarVisible)
                }, completion: { [weak self] finished in
                    guard let self, finished else { return }
                    toolbarPreviewsOverlay.isHidden = true
                    if navigationBarHidden {
                        delegate.setNavigationBar(hidden: true, animated: false)
                    }
                })

            case (.leading, .trailing), (.trailing, .leading), (.top, .pinned), (.pinned, .top):
                // Move from side to side or vertically
                let velocity = velocity(from: velocityPoint, newPosition: newPosition)
                let newState = State(position: newPosition, visible: true)
                setConstraints(for: newState, statusBarVisible: statusBarVisible)
                delegate.annotationToolbarWillChange(state: newState, statusBarVisible: statusBarVisible)
                delegate.topDidChange(forToolbarState: newState)
                delegate.setNeedsLayout()

                delegate.hideSidebarIfNeeded(forPosition: newPosition, isToolbarSmallerThanMinWidth: controller.availableWidth < AnnotationToolbarLayout.horizontal.minimumLength, animated: true)

                if !navigationBarHidden && delegate.isNavigationBarHidden {
                    delegate.setNavigationBar(hidden: false, animated: false)
                    delegate.setNavigationBar(alpha: 0)
                }

                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: velocity, options: [], animations: { [weak self] in
                    guard let self else { return }
                    delegate.layoutIfNeeded()
                    toolbarPreviewsOverlay.alpha = 0
                    delegate.setNavigationBar(alpha: navigationBarHidden ? 0 : 1)
                    delegate.setDocumentInterface(hidden: !statusBarVisible)
                    delegate.updateStatusBar()
                }, completion: { [weak self] finished in
                    guard let self, finished else { return }
                    toolbarPreviewsOverlay.isHidden = true
                    if navigationBarHidden {
                        delegate.setNavigationBar(hidden: true, animated: false)
                    }
                })

            case (.top, .leading), (.top, .trailing), (.leading, .top), (.leading, .pinned), (.trailing, .top), (.trailing, .pinned), (.pinned, .leading), (.pinned, .trailing):
                let velocity = velocity(from: velocityPoint, newPosition: newPosition)
                UIView.animate(withDuration: 0.1, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: velocity, options: [], animations: { [weak self] in
                    guard let self else { return }
                    let newFrame = controller.view.frame.offsetBy(dx: velocityPoint.x / 10, dy: velocityPoint.y / 10)
                    controller.view.frame = newFrame
                    controller.setContentVisible(false)
                }, completion: { [weak self] finished in
                    guard let self, finished else { return }

                    if !navigationBarHidden && delegate.isNavigationBarHidden {
                        delegate.setNavigationBar(hidden: false, animated: false)
                        delegate.setNavigationBar(alpha: 0)
                    }

                    controller.prepareForSizeChange()
                    let newState = State(position: newPosition, visible: true)
                    setConstraints(for: newState, statusBarVisible: statusBarVisible)
                    delegate.annotationToolbarWillChange(state: newState, statusBarVisible: statusBarVisible)
                    delegate.layoutIfNeeded()
                    controller.sizeDidChange()
                    delegate.layoutIfNeeded()
                    delegate.topDidChange(forToolbarState: newState)

                    delegate.hideSidebarIfNeeded(forPosition: newPosition, isToolbarSmallerThanMinWidth: controller.availableWidth < AnnotationToolbarLayout.horizontal.minimumLength, animated: true)

                    UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: velocity, options: [], animations: { [weak self] in
                        guard let self else { return }
                        controller.setContentVisible(true)
                        delegate.layoutIfNeeded()
                        toolbarPreviewsOverlay.alpha = 0
                        delegate.setNavigationBar(alpha: navigationBarHidden ? 0 : 1)
                        delegate.setDocumentInterface(hidden: !statusBarVisible)
                        delegate.updateStatusBar()
                    }, completion: { [weak self] finished in
                        guard let self, finished else { return }
                        toolbarPreviewsOverlay.isHidden = true
                        if navigationBarHidden {
                            delegate.setNavigationBar(hidden: true, animated: false)
                        }
                    })
                })
            }

            func velocity(from panVelocity: CGPoint, newPosition: State.Position) -> CGFloat {
                let currentPosition: CGFloat
                let endPosition: CGFloat
                let velocity: CGFloat

                switch newPosition {
                case .top:
                    velocity = panVelocity.y
                    currentPosition = controller.view.frame.minY
                    endPosition = delegate.containerView.safeAreaInsets.top

                case .leading:
                    velocity = panVelocity.x
                    currentPosition = controller.view.frame.minX
                    endPosition = 0

                case .trailing:
                    velocity = panVelocity.x
                    currentPosition = controller.view.frame.maxX
                    endPosition = delegate.containerView.frame.width

                case .pinned:
                    velocity = panVelocity.y
                    currentPosition = controller.view.frame.minY
                    endPosition = delegate.containerView.safeAreaInsets.top
                }

                return abs(velocity / (endPosition - currentPosition))
            }
        }
    }

    private func setAnnotationToolbarHandleMinimumLongPressDuration(forPosition position: State.Position) {
        switch position {
        case .leading, .trailing:
            dragHandleLongPressRecognizer.minimumPressDuration = 0.3

        case .top, .pinned:
            dragHandleLongPressRecognizer.minimumPressDuration = 0
        }
    }

    // MARK: - Previews

    private func showPreviews() {
        updatePositionOverlayViews(
            currentHeight: controller.view.frame.height,
            containerView: delegate.containerView,
            additionalInsets: delegate.additionalToolbarInsets,
            position: delegate.toolbarState.position,
            statusBarVisible: delegate.statusBarVisible
        )
        toolbarPreviewsOverlay.alpha = 0
        toolbarPreviewsOverlay.isHidden = false

        UIView.animate(withDuration: 0.2, animations: { [weak self] in
            guard let self else { return }
            toolbarPreviewsOverlay.alpha = 1
            delegate.setNavigationBar(alpha: 0)
        })

        func updatePositionOverlayViews(currentHeight: CGFloat, containerView: UIView, additionalInsets: NSDirectionalEdgeInsets, position: State.Position, statusBarVisible: Bool) {
            let topToolbarsAvailable = horizontalSpace >= AnnotationToolbarLayout.horizontal.minimumLength
            let verticalHeight: CGFloat
            switch position {
            case .leading, .trailing:
                // Position the preview so that the bottom of preview matches actual bottom of toolbar, add offset for dashed border
                let offset = AnnotationToolbarLayout.horizontal.thickness * (statusBarVisible ? 1 : 2)
                verticalHeight = currentHeight - offset + (DashedView.dashWidth * 2) + 1

            case .top, .pinned:
                let yMax = containerView.frame.size.height - additionalInsets.top - additionalInsets.bottom
                verticalHeight = min(yMax - currentHeight - (position == .pinned ? navigationBarHeight : 0), AnnotationToolbarLayout.estimatedVerticalHeight)
            }

            toolbarPinnedPreview.isHidden = !topToolbarsAvailable || (position == .top && !statusBarVisible)
            inbetweenTopDashedView.isHidden = toolbarPinnedPreview.isHidden
            if !toolbarPinnedPreview.isHidden {
                // Change height based on current position so that preview is shown around currently visible toolbar
                let baseHeight = position == .pinned ? AnnotationToolbarLayout.horizontal.thickness : navigationBarHeight
                toolbarPinnedPreviewHeight.constant = baseHeight + topOffsets(statusBarVisible: statusBarVisible).safeTop - (position == .top ? 1 : 0)
            }
            toolbarTopPreview.isHidden = !topToolbarsAvailable
            toolbarLeadingPreviewHeight.constant = verticalHeight
            toolbarTrailingPreviewHeight.constant = verticalHeight
            toolbarPreviewsOverlay.layoutIfNeeded()
        }
    }

    private func setHighlightSelected(at position: State.Position) {
        switch position {
        case .top:
            toolbarLeadingPreview.backgroundColor = previewBackgroundColor
            toolbarLeadingPreview.dashColor = previewDashColor
            toolbarTrailingPreview.backgroundColor = previewBackgroundColor
            toolbarTrailingPreview.dashColor = previewDashColor
            toolbarTopPreview.backgroundColor = previewSelectedBackgroundColor
            toolbarTopPreview.dashColor = previewSelectedDashColor
            toolbarPinnedPreview.backgroundColor = previewBackgroundColor
            toolbarPinnedPreview.dashColor = previewDashColor

        case .leading:
            toolbarLeadingPreview.backgroundColor = previewSelectedBackgroundColor
            toolbarLeadingPreview.dashColor = previewSelectedDashColor
            toolbarTrailingPreview.backgroundColor = previewBackgroundColor
            toolbarTrailingPreview.dashColor = previewDashColor
            toolbarTopPreview.backgroundColor = previewBackgroundColor
            toolbarTopPreview.dashColor = previewDashColor
            toolbarPinnedPreview.backgroundColor = previewBackgroundColor
            toolbarPinnedPreview.dashColor = previewDashColor

        case .trailing:
            toolbarLeadingPreview.backgroundColor = previewBackgroundColor
            toolbarLeadingPreview.dashColor = previewDashColor
            toolbarTrailingPreview.backgroundColor = previewSelectedBackgroundColor
            toolbarTrailingPreview.dashColor = previewSelectedDashColor
            toolbarTopPreview.backgroundColor = previewBackgroundColor
            toolbarTopPreview.dashColor = previewDashColor
            toolbarPinnedPreview.backgroundColor = previewBackgroundColor
            toolbarPinnedPreview.dashColor = previewDashColor

        case .pinned:
            toolbarLeadingPreview.backgroundColor = previewBackgroundColor
            toolbarLeadingPreview.dashColor = previewDashColor
            toolbarTrailingPreview.backgroundColor = previewBackgroundColor
            toolbarTrailingPreview.dashColor = previewDashColor
            toolbarTopPreview.backgroundColor = previewBackgroundColor
            toolbarTopPreview.dashColor = previewDashColor
            toolbarPinnedPreview.backgroundColor = previewSelectedBackgroundColor
            toolbarPinnedPreview.dashColor = previewSelectedDashColor
        }
    }
}

extension AnnotationToolbarHandler: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let longPressRecognizer = gestureRecognizer as? UILongPressGestureRecognizer else { return true }

        let location = longPressRecognizer.location(in: controller.view)
        let currentLocation: CGFloat
        let border: CGFloat

        switch delegate.toolbarState.position {
        case .pinned, .top:
            currentLocation = location.x
            border = controller.view.frame.width - AnnotationToolbarLayout.dragHandleLength

        case .leading, .trailing:
            currentLocation = location.y
            border = controller.view.frame.height - AnnotationToolbarLayout.dragHandleLength
        }
        return currentLocation >= border
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }
}
