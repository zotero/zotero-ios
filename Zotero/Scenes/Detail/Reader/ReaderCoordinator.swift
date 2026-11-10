//
//  ReaderCoordinator.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 6/9/24.
//  Copyright © 2024 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit
import CocoaLumberjackSwift
import OrderedCollections
import RealmSwift
import RxSwift

struct ReaderLayout {
    /// Sidebar width used when it doesn't span the whole reader width.
    static let fixedSidebarWidth: CGFloat = 320
    /// Minimum width left for the document when the sidebar is shown next to it.
    static let minReaderWidth: CGFloat = 200
    /// Readers narrower than this can't fit the fixed width sidebar next to a document of minimum width.
    static let compactWidthLimit: CGFloat = fixedSidebarWidth + minReaderWidth

    /// Decides whether width of given size is "compact", i.e. it can't fit the fixed width sidebar next to a document of minimum width.
    /// - parameter size: Size of current view.
    /// - returns: `true` if view size is compact, `false` otherwise.
    static func isCompactWidth(size: CGSize) -> Bool {
        return size.width < compactWidthLimit
    }
}

protocol ReaderError: Error {
    var title: String { get }
    var message: String { get }
    
    var documentShouldClose: Bool { get }
}

protocol ReaderState {
    var userId: Int { get }
    var username: String { get }
    var displayName: String { get }

    var library: Library { get }

    var selectedReaderAnnotation: ReaderAnnotation? { get }

    var allowsPageLabelEditing: Bool { get }

    var textFont: UIFont { get }
    var textEditorFont: UIFont { get }
    var commentFont: UIFont { get }
}

extension ReaderState {
    var displayName: String {
        return Defaults.shared.displayName
    }

    var textFont: UIFont {
        return PDFReaderLayout.annotationLayout.font
    }

    var textEditorFont: UIFont {
        return AnnotationPopoverLayout.annotationLayout.font
    }

    var commentFont: UIFont {
        return PDFReaderLayout.annotationLayout.font
    }
}

struct ReaderAnnotationsChanges: OptionSet {
    typealias RawValue = UInt8

    let rawValue: UInt8

    static let annotations = ReaderAnnotationsChanges(rawValue: 1 << 0)
    static let selection = ReaderAnnotationsChanges(rawValue: 1 << 1)
    static let activeComment = ReaderAnnotationsChanges(rawValue: 1 << 2)
    static let sidebarEditing = ReaderAnnotationsChanges(rawValue: 1 << 3)
    static let sidebarEditingSelection = ReaderAnnotationsChanges(rawValue: 1 << 4)
    static let filter = ReaderAnnotationsChanges(rawValue: 1 << 5)
    static let library = ReaderAnnotationsChanges(rawValue: 1 << 6)
    static let appearance = ReaderAnnotationsChanges(rawValue: 1 << 7)
}

/// State of a reader's annotations sidebar. Reader specific parts are provided by `source`, reader specific data is kept by each state.
protocol ReaderAnnotationsState: ViewModelState, ReaderState {
    associatedtype Source: ReaderAnnotationsSource
    typealias Key = Source.Key

    var configuration: ReaderAnnotationsSidebarConfiguration { get }
    var source: Source { get }

    var library: Library { get set }
    var appearance: ReaderSettings.Appearance { get set }
    var interfaceStyle: UIUserInterfaceStyle { get set }
    /// Frozen annotations of the document, sorted by sort index. `nil` until the document is loaded.
    var databaseAnnotations: Results<RItem>? { get set }
    /// Keys of annotations shown in the sidebar, `allKeys` without `hiddenKeys`.
    var sortedKeys: OrderedSet<Key> { get set }
    /// Keys of all annotations which can be listed in the sidebar, ignoring `searchTerm` and `filter`.
    var allKeys: OrderedSet<Key> { get set }
    /// Keys of annotations hidden by `searchTerm` and `filter`, decided only when one of them changes.
    var hiddenKeys: Set<Key> { get set }
    /// `true` if the listed annotations are at least two and have tags or differ in color, so that filtering them makes sense.
    var isFilterAvailable: Bool { get set }
    var updatedAnnotationKeys: [Key]? { get set }
    var selectedAnnotationKey: Key? { get set }
    var selectionFromSidebar: Bool { get set }
    var selectedAnnotationCommentActive: Bool { get set }
    /// Selected annotations when annotations are being edited in sidebar.
    var selectedAnnotationsDuringEditing: Set<Key> { get set }
    var focusOnSelectionIfNeeded: Bool { get set }
    var sidebarEditingEnabled: Bool { get set }
    var deletionEnabled: Bool { get set }
    /// Can be `true` only if merging is enabled in `configuration`.
    var mergingEnabled: Bool { get set }
    var searchTerm: String? { get set }
    var filter: AnnotationsFilter? { get set }
    var changes: ReaderAnnotationsChanges { get set }
    var outgoingAction: ReaderAnnotationsOutputAction<Key>? { get set }
    /// Pages with annotations, for readers which list annotations by page. Empty otherwise.
    var annotationPages: IndexSet { get set }
}

extension ReaderAnnotationsState {
    func annotation(for key: Key) -> Source.Annotation? {
        return source.annotation(for: key, databaseAnnotations: databaseAnnotations)
    }

    func readerAnnotation(for key: Key) -> ReaderAnnotation? {
        return source.readerAnnotation(for: key, databaseAnnotations: databaseAnnotations)
    }

    var selectedReaderAnnotation: ReaderAnnotation? {
        guard let selectedAnnotationKey else { return nil }
        return readerAnnotation(for: selectedAnnotationKey)
    }
}

enum ReaderAnnotationsAction<Key: Hashable> {
    case initializeSortedKeys
    /// - parameter annotationPages: Pages with annotations, for readers which list annotations by page. Empty otherwise.
    case setAnnotations(
        changedAnnotationKeys: [Key]?,
        selectedAnnotationKey: Key?,
        selectionFromDocument: Bool,
        databaseAnnotations: Results<RItem>?,
        annotationPages: IndexSet
    )
    case setSelection(
        selectedAnnotationKey: Key?,
        selectionFromDocument: Bool
    )
    case setCommentActive(Bool)
    case setSidebarEditingEnabled(Bool)
    case selectAnnotationDuringEditing(Key)
    case deselectAnnotationDuringEditing(Key)
    /// Only performed if merging is enabled in the sidebar configuration.
    case mergeSelectedAnnotations
    case removeSelectedAnnotations
    case setSearchTerm(String)
    case setFilter(AnnotationsFilter?)
    case setLibrary(Library)
    case setAppearance(appearance: ReaderSettings.Appearance, interfaceStyle: UIUserInterfaceStyle)
    case send(ReaderAnnotationsOutputAction<Key>)
}

/// Changes requested by the sidebar, which are performed by the reader.
enum ReaderAnnotationsOutputAction<Key: Hashable> {
    case setTags(key: Key, tags: [Tag])
    /// `fontSize` and `pageLabel` are used only by readers which support them.
    case updateAnnotationProperties(
        key: Key,
        type: AnnotationType,
        color: String,
        lineWidth: CGFloat,
        fontSize: CGFloat,
        pageLabel: String,
        highlightText: NSAttributedString,
        highlightFont: UIFont
    )
    case removeAnnotation(Key)
    case setComment(key: Key, comment: NSAttributedString)
    /// Only sent if merging is enabled in the sidebar configuration.
    case mergeAnnotations(Set<Key>)
    case removeAnnotations(Set<Key>)
}

protocol ReaderCoordinatorDelegate: AnyObject {
    func show(error: ReaderError)
    func showToolSettings(
        tool: AnnotationTool,
        colorHex: String?,
        sizeValue: Float?,
        sourceItem: UIPopoverPresentationControllerSourceItem,
        userInterfaceStyle: UIUserInterfaceStyle,
        valueChanged: @escaping (String?, Float?) -> Void
    )
}

protocol ReaderSidebarCoordinatorDelegate: AnyObject {
    func showTagPicker(libraryId: LibraryIdentifier, selected: Set<Tag.ID>, userInterfaceStyle: UIUserInterfaceStyle?, picked: @escaping ([Tag]) -> Void)
    func showCellOptions(
        for annotation: ReaderAnnotation,
        userId: Int,
        library: Library,
        highlightFont: UIFont,
        allowsPageLabelEditing: Bool,
        sender: UIButton,
        userInterfaceStyle: UIUserInterfaceStyle,
        saveAction: @escaping AnnotationEditSaveAction,
        deleteAction: @escaping AnnotationEditDeleteAction
    )
    func showAnnotationPopover(
        state: ReaderState,
        sourceRect: CGRect,
        popoverDelegate: UIPopoverPresentationControllerDelegate,
        userInterfaceStyle: UIUserInterfaceStyle
    ) -> PublishSubject<AnnotationPopoverState>?
    func showFilterPopup(
        from barButton: UIBarButtonItem,
        filter: AnnotationsFilter?,
        availableColors: [String],
        availableTags: [Tag],
        userInterfaceStyle: UIUserInterfaceStyle,
        completed: @escaping (AnnotationsFilter?) -> Void
    )
}

protocol ReaderAnnotationsDelegate: AnyObject {
    func parseAndCacheIfNeededAttributedText(for annotation: ReaderAnnotation, with font: UIFont) -> NSAttributedString?
    func parseAndCacheIfNeededAttributedComment(for annotation: ReaderAnnotation) -> NSAttributedString?
}

protocol ReaderCoordinator: Coordinator, ReaderCoordinatorDelegate, ReaderSidebarCoordinatorDelegate {
    var controllers: Controllers { get }
    var searchController: DocumentSearchViewController? { get set }

    func showSearch(text: String?, sender: UIBarButtonItem, userInterfaceStyle: UIUserInterfaceStyle, createHandler: @escaping () -> DocumentSearchHandler)
}

extension ReaderCoordinator {
    func showSearch(text: String?, sender: UIBarButtonItem, userInterfaceStyle: UIUserInterfaceStyle, createHandler: @escaping () -> DocumentSearchHandler) {
        DDLogInfo("ReaderCoordinator: show search")

        if let searchController {
            if let controller = searchController.presentingViewController {
                controller.dismiss(animated: true) { [weak self] in
                    self?.showSearch(text: text, sender: sender, userInterfaceStyle: userInterfaceStyle, createHandler: createHandler)
                }
                return
            }

            let controller = presentationController(for: searchController)
            searchController.text = text

            navigationController?.present(controller, animated: true, completion: nil)
            return
        }

        let viewController = DocumentSearchViewController(text: text, handler: createHandler())
        let controller = presentationController(for: viewController)
        searchController = viewController
        navigationController?.present(controller, animated: true, completion: nil)

        func presentationController(for searchController: DocumentSearchViewController) -> UIViewController {
            let controller: UIViewController
            if UIDevice.current.userInterfaceIdiom == .pad {
                controller = searchController
            } else {
                controller = searchController.navigationController ?? UINavigationController(rootViewController: searchController)
            }
            controller.overrideUserInterfaceStyle = userInterfaceStyle
            controller.modalPresentationStyle = .popover
            controller.popoverPresentationController?.sourceItem = (navigationController?.isNavigationBarHidden == false) ? sender : navigationController?.view
            controller.popoverPresentationController?.sourceRect = .zero
            return controller
        }
    }
}

extension ReaderCoordinator {
    func show(error: ReaderError) {
        let controller = UIAlertController(title: error.title, message: error.message, preferredStyle: .alert)
        if error.documentShouldClose {
            controller.addAction(UIAlertAction(title: L10n.close, style: .default, handler: { [weak self] _ in
                self?.navigationController?.dismiss(animated: true)
            }))
        } else {
            controller.addAction(UIAlertAction(title: L10n.ok, style: .default))
        }
        navigationController?.present(controller, animated: true)
    }

    func showToolSettings(
        tool: AnnotationTool,
        colorHex: String?,
        sizeValue: Float?,
        sourceItem: UIPopoverPresentationControllerSourceItem,
        userInterfaceStyle: UIUserInterfaceStyle,
        valueChanged: @escaping (String?, Float?) -> Void
    ) {
        DDLogInfo("ReaderCoordinator: show tool settings for \(tool)")
        let state = AnnotationToolOptionsState(tool: tool, colorHex: colorHex, size: sizeValue)
        let handler = AnnotationToolOptionsActionHandler()
        let controller = AnnotationToolOptionsViewController(viewModel: ViewModel(initialState: state, handler: handler), valueChanged: valueChanged)

        switch UIDevice.current.userInterfaceIdiom {
        case .pad:
            controller.overrideUserInterfaceStyle = userInterfaceStyle
            controller.modalPresentationStyle = .popover
            controller.popoverPresentationController?.sourceItem = sourceItem
            navigationController?.present(controller, animated: true, completion: nil)

        default:
            let navigationController = UINavigationController(rootViewController: controller)
            navigationController.modalPresentationStyle = .formSheet
            navigationController.overrideUserInterfaceStyle = userInterfaceStyle
            self.navigationController?.present(navigationController, animated: true, completion: nil)
        }
    }
}

extension ReaderCoordinator {
    func showTagPicker(libraryId: LibraryIdentifier, selected: Set<Tag.ID>, userInterfaceStyle: UIUserInterfaceStyle?, picked: @escaping ([Tag]) -> Void) {
        guard let navigationController, let parentCoordinator = parentCoordinator as? DetailCoordinator else { return }
        parentCoordinator.showTagPicker(libraryId: libraryId, selected: selected, userInterfaceStyle: userInterfaceStyle, navigationController: navigationController, picked: picked)
    }

    func showCellOptions(
        for annotation: any ReaderAnnotation,
        userId: Int,
        library: Library,
        highlightFont: UIFont,
        allowsPageLabelEditing: Bool,
        sender: UIButton,
        userInterfaceStyle: UIUserInterfaceStyle,
        saveAction: @escaping AnnotationEditSaveAction,
        deleteAction: @escaping AnnotationEditDeleteAction
    ) {
        let navigationController = NavigationViewController()
        navigationController.overrideUserInterfaceStyle = userInterfaceStyle

        let highlightText: NSAttributedString = (self.navigationController?.viewControllers.first as? ReaderAnnotationsDelegate)?
            .parseAndCacheIfNeededAttributedText(for: annotation, with: highlightFont) ?? .init(string: "")
        let coordinator = AnnotationEditCoordinator(
            data: AnnotationEditState.Data(
                type: annotation.type,
                isEditable: annotation.editability(currentUserId: userId, library: library) == .editable,
                allowsPageLabelEditing: allowsPageLabelEditing,
                color: annotation.color,
                lineWidth: annotation.lineWidth ?? 0,
                pageLabel: annotation.pageLabel,
                highlightText: highlightText,
                highlightFont: highlightFont,
                fontSize: annotation.fontSize
            ),
            saveAction: saveAction,
            deleteAction: deleteAction,
            navigationController: navigationController,
            controllers: controllers
        )
        coordinator.parentCoordinator = self
        childCoordinators.append(coordinator)
        coordinator.start(animated: false)

        if UIDevice.current.userInterfaceIdiom == .pad {
            navigationController.modalPresentationStyle = .popover
            navigationController.popoverPresentationController?.sourceItem = sender
            navigationController.popoverPresentationController?.permittedArrowDirections = .left
        }

        self.navigationController?.present(navigationController, animated: true, completion: nil)
    }

    func showAnnotationPopover(
        state: ReaderState,
        sourceRect: CGRect,
        popoverDelegate: UIPopoverPresentationControllerDelegate,
        userInterfaceStyle: UIUserInterfaceStyle
    ) -> PublishSubject<AnnotationPopoverState>? {
        guard let currentNavigationController = navigationController, let annotation = state.selectedReaderAnnotation else { return nil }

        DDLogInfo("ReaderCoordinator: show annotation popover")

        if let coordinator = childCoordinators.last, coordinator is AnnotationPopoverCoordinator {
            DDLogWarn("ReaderCoordinator: another annotation popover is already showing, ignoring")
        }

        let navigationController = NavigationViewController()
        navigationController.overrideUserInterfaceStyle = userInterfaceStyle
        let author = state.library.identifier == .custom(.myLibrary) ? "" : annotation.author(displayName: state.displayName, username: state.username)
        let comment: NSAttributedString = (currentNavigationController.viewControllers.first as? ReaderAnnotationsDelegate)?
            .parseAndCacheIfNeededAttributedComment(for: annotation) ?? .init(string: "")
        let annotationText: NSAttributedString = (currentNavigationController.viewControllers.first as? ReaderAnnotationsDelegate)?
            .parseAndCacheIfNeededAttributedText(for: annotation, with: state.textEditorFont) ?? .init(string: "")
        let editability = annotation.editability(currentUserId: state.userId, library: state.library)
        let data = AnnotationPopoverState.Data(
            libraryId: state.library.identifier,
            type: annotation.type,
            isEditable: editability == .editable,
            allowsPageLabelEditing: state.allowsPageLabelEditing,
            author: author,
            comment: comment,
            color: annotation.color,
            lineWidth: annotation.lineWidth ?? 0,
            pageLabel: annotation.pageLabel,
            highlightText: annotationText,
            highlightFont: state.textEditorFont,
            tags: annotation.tags,
            showsDeleteButton: editability != .notEditable
        )
        let coordinator = AnnotationPopoverCoordinator(data: data, navigationController: navigationController, controllers: controllers)
        coordinator.parentCoordinator = self
        childCoordinators.append(coordinator)
        coordinator.start(animated: false)

        if UIDevice.current.userInterfaceIdiom == .pad {
            // Since iOS 18, crashes have been such as
            //   *** Terminating app due to uncaught exception 'CALayerInvalidGeometry', reason:
            //   'CALayer position contains NaN: [219 nan]. Layer: <CALayer:0x152de6320; position = CGPoint (19 -inf); bounds = CGRect (0 0; 400 267.5); delegate = <_UIPopoverView: 0x160d92600;
            //   frame = (-181 -inf; 400 267.5); layer = <CALayer: 0x152de6320>>; sublayers = (<CALayer: 0x13b67a080>, <CALayer: 0x13bc97b60>); opaque = YES; anchorPoint = CGPoint (0.5 0.5);
            //   transform = CATransform3D (1 0 0 0; 0 1 0 0; 0 0 1 0; 0 0 0 1); opacity = 1; animations = []>'
            // Since the source rect has been computed from the annotation rect data, it's not impossible to get such a result.
            // In this case, it is logged and the default CGNull is used instead, that will anchor the popover to the source view.
            var safeSourceRect = sourceRect
            if ![sourceRect.origin.x, sourceRect.origin.y, sourceRect.size.width, sourceRect.size.height].allSatisfy({ $0.isFinite && !$0.isNaN }) {
                DDLogWarn("ReaderCoordinator: asked to show popover annotation using source rect \(sourceRect), using default CGNull insted")
                safeSourceRect = .null
            }
            navigationController.modalPresentationStyle = .popover
            navigationController.popoverPresentationController?.sourceView = currentNavigationController.view
            navigationController.popoverPresentationController?.sourceRect = safeSourceRect
            navigationController.popoverPresentationController?.permittedArrowDirections = [.left, .right]
            navigationController.popoverPresentationController?.delegate = popoverDelegate
        }

        currentNavigationController.present(navigationController, animated: true, completion: nil)

        return coordinator.viewModelObservable
    }

    func showFilterPopup(
        from barButton: UIBarButtonItem,
        filter: AnnotationsFilter?,
        availableColors: [String],
        availableTags: [Tag],
        userInterfaceStyle: UIUserInterfaceStyle,
        completed: @escaping (AnnotationsFilter?) -> Void
    ) {
        DDLogInfo("ReaderCoordinator: show annotations filter popup")

        let navigationController = NavigationViewController()
        navigationController.overrideUserInterfaceStyle = userInterfaceStyle
        let coordinator = AnnotationsFilterPopoverCoordinator(
            initialFilter: filter,
            availableColors: availableColors,
            availableTags: availableTags,
            navigationController: navigationController,
            controllers: controllers,
            completionHandler: completed
        )
        coordinator.parentCoordinator = self
        childCoordinators.append(coordinator)
        coordinator.start(animated: false)

        if UIDevice.current.userInterfaceIdiom == .pad {
            navigationController.modalPresentationStyle = .popover
            navigationController.popoverPresentationController?.sourceItem = barButton
            navigationController.popoverPresentationController?.permittedArrowDirections = .down
        }

        self.navigationController?.present(navigationController, animated: true, completion: nil)
    }
}

protocol ReaderViewController: UIViewController {
    var key: String { get }
    var currentSystemUserInterfaceStyle: UIUserInterfaceStyle { get }

    func updateInterface(to appearance: ReaderSettings.Appearance)
    func presentedUserInterfaceStyle(for appearance: ReaderSettings.Appearance) -> UIUserInterfaceStyle
    func updatePresentedReaderInterface(to appearance: ReaderSettings.Appearance)
}

extension ReaderViewController {
    var currentSystemUserInterfaceStyle: UIUserInterfaceStyle {
        // While a presented controller covers the reader (e.g. reading mode), the reader's view is not in a window, so the window scene is taken from the presented one.
        let windowScene = view.window?.windowScene ?? navigationController?.presentedViewController?.view.window?.windowScene
        return windowScene?.traitCollection.userInterfaceStyle ?? traitCollection.userInterfaceStyle
    }

    func updateInterface(to appearance: ReaderSettings.Appearance) {
        navigationController?.overrideUserInterfaceStyle = appearance.userInterfaceStyle
        updatePresentedReaderInterface(to: appearance)
    }

    func presentedUserInterfaceStyle(for appearance: ReaderSettings.Appearance) -> UIUserInterfaceStyle {
        switch appearance {
        case .automatic:
            // Set explicitly, since the reader's interface style is changing at the same time, so it can't be inherited reliably.
            return currentSystemUserInterfaceStyle

        case .light, .sepia:
            return .light

        case .dark:
            return .dark
        }
    }

    func updatePresentedReaderInterface(to appearance: ReaderSettings.Appearance) {
        guard let presented = navigationController?.presentedViewController else { return }
        if let reader = (presented as? UINavigationController)?.viewControllers.first as? ReaderViewController {
            // A presented reader (e.g. reading mode) shares the appearance, and applies it with its own rules, including to what it presents.
            reader.updateInterface(to: appearance)
            return
        }
        presented.overrideUserInterfaceStyle = presentedUserInterfaceStyle(for: appearance)
    }
}
