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
        enum Position: Int, Codable, CaseIterable {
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
    private let toolbarPreviewsOverlay = UIView()
    private var previews: [State.Position: DashedView] = [:]
    private var previewFrames: [State.Position: CGRect] = [:]
    private var highlightedPosition: State.Position?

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
        cancelDrag()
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

    private func verticalPlacement(position: State.Position, statusBarVisible: Bool) -> (top: CGFloat, side: CGFloat, availableHeight: CGFloat) {
        let top = topOffsets(statusBarVisible: statusBarVisible).total
        let height = delegate.verticalToolbarBottomLimit(for: position) - top
        let regular = AnnotationToolbarLayout.regularInset
        let regularLength = controller.regularVerticalLength(includingPlayback: !statusBarVisible)
        let inset = height >= regularLength + 2 * regular ? regular : AnnotationToolbarLayout.compactInset
        let safeArea = delegate.containerView.safeAreaInsets
        let additional = delegate.additionalToolbarInsets
        let edge = position == .leading ? max(safeArea.left, additional.leading) : max(safeArea.right, additional.trailing)
        let verticalInset = min(inset, max(0, (height - AnnotationToolbarLayout.vertical.minimumLength) / 2))
        return (top + verticalInset, edge + inset, max(0, height - 2 * verticalInset))
    }

    private func layoutVerticalToolbar(position: State.Position, statusBarVisible: Bool) {
        let placement = verticalPlacement(position: position, statusBarVisible: statusBarVisible)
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
                    let corners = windowCornerGuide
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
        UIView.animate(withDuration: 0.2, animations: { [weak self] in
            guard let self else { return }
            delegate.setNavigationBar(alpha: delegate.isNavigationBarHidden ? 0 : 1)
            toolbarPreviewsOverlay.alpha = 0
        }, completion: { [weak self] finished in
            guard let self, finished else { return }
            toolbarPreviewsOverlay.isHidden = true
        })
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
            setAnnotationToolbarHandleMinimumLongPressDuration(forPosition: position)
            toolbarInitialFrame = nil

        default:
            break
        }

        func showPreviewsOnDragIfNeeded(translation: CGPoint, velocity: CGPoint, currentPosition: State.Position) {
            guard toolbarPreviewsOverlay.isHidden || toolbarPreviewsOverlay.alpha == 0 else { return }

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

                let distance = abs(endPosition - currentPosition)
                return distance > 0 ? abs(velocity) / distance : 0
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
        guard let activeLayout else { return }
        if toolbarInitialFrame == nil {
            updatePreviewFrames()
        }
        guard !previewFrames.isEmpty else { return }

        // Top represents the document's upper edge. Keep the outlines fixed as the highlight moves.
        for (position, preview) in previews {
            guard var frame = previewFrames[position] else {
                preview.isHidden = true
                continue
            }
            switch position {
            case .leading, .trailing:
                if let above = previewFrames[.top] ?? previewFrames[.pinned] {
                    let y = max(frame.minY, above.maxY + AnnotationToolbarLayout.compactInset)
                    frame.size.height = max(0, frame.maxY - y)
                    frame.origin.y = y
                }

            case .pinned:
                if let top = previewFrames[.top] {
                    frame.size.height = min(frame.height, top.minY - AnnotationToolbarLayout.horizontalBarPadding - frame.minY)
                }

            case .top:
                break
            }
            preview.isHidden = frame.isEmpty
            preview.frame = frame
        }
        setHighlightSelected(at: activeLayout.state.position)
        toolbarPreviewsOverlay.alpha = 0
        toolbarPreviewsOverlay.isHidden = false

        UIView.animate(withDuration: 0.2, animations: { [weak self] in
            guard let self else { return }
            toolbarPreviewsOverlay.alpha = 1
            delegate.setNavigationBar(alpha: 0)
        })
    }

    private func updatePreviewFrames() {
        previewFrames.removeAll(keepingCapacity: true)
        highlightedPosition = nil
        guard let activeLayout else { return }
        let container = delegate.containerView
        let statusBarVisible = activeLayout.statusBarVisible
        let current = activeLayout.state.position
        let insets = delegate.additionalToolbarInsets
        if horizontalSpace >= AnnotationToolbarLayout.horizontal.minimumLength {
            if current != .top || statusBarVisible {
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

        for position in [State.Position.leading, .trailing] {
            let placement = verticalPlacement(position: position, statusBarVisible: statusBarVisible)
            guard placement.availableHeight >= AnnotationToolbarLayout.vertical.minimumLength else { continue }
            let width = AnnotationToolbarLayout.vertical.thickness
            let x = position == .leading ? placement.side : container.bounds.width - placement.side - width
            let height = controller.fittedVerticalLength(availableHeight: placement.availableHeight, includingPlayback: !statusBarVisible)
            previewFrames[position] = CGRect(x: x, y: placement.top, width: width, height: height)
        }

        func horizontalFrame(pinned: Bool, interfaceVisible: Bool) -> CGRect? {
            // Pinning closes the sidebar. Top keeps the document's current width.
            let leading = pinned ? 0 : max(0, insets.leading)
            let trailing = pinned ? 0 : max(0, insets.trailing)
            var left = leading
            var right = container.bounds.width - trailing
            if #available(iOS 26.0, *) {
                let margins = container.layoutMarginsGuide.layoutFrame
                left += margins.minX
                right = margins.maxX - trailing
                if pinned || !interfaceVisible {
                    let guide = windowCornerGuide
                    if let root = guide.owningView, !guide.layoutFrame.isEmpty {
                        let corners = root.convert(guide.layoutFrame, to: container)
                        left = max(left, corners.minX)
                        right = min(right, corners.maxX)
                    }
                }
            }
            guard right - left >= AnnotationToolbarLayout.horizontal.minimumLength else { return nil }
            let top = horizontalToolbarTop(isPinned: pinned, statusBarVisible: interfaceVisible)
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
        return Self.dropPosition(at: point, swipe: isSwipe(fromVelocity: velocity) ? velocity : nil, document: document, frames: previewFrames)
    }

    static func dropPosition(at point: CGPoint, swipe: CGPoint?, document: CGRect, frames: [State.Position: CGRect]) -> State.Position? {
        if let swipe {
            let target: State.Position
            if abs(swipe.y) > abs(swipe.x) {
                target = .top
            } else {
                target = swipe.x < 0 ? .leading : .trailing
            }
            return frames[target] == nil ? nil : target
        }

        if let pinned = frames[.pinned] {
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
