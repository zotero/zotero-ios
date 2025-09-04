//
//  ItemsTableViewHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 24/02/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import CocoaLumberjackSwift
import RealmSwift
import RxSwift

typealias ItemContextualActionCompletion = (Bool) -> Void

protocol ItemsTableViewHandlerDelegate: AnyObject {
    var isInViewHierarchy: Bool { get }
    var collectionKey: String? { get }
    var library: Library { get }

    func process(action: ItemAction.Kind, at indexPath: IndexPath, contextualActionCompletion: ItemContextualActionCompletion?)
    /// Returns `true` if the tap action was performed.
    @discardableResult
    func process(tapAction action: ItemsTableViewHandler.TapAction) -> Bool
    func process(dragAndDropAction action: ItemsTableViewHandler.DragAndDropAction)
}

protocol ItemsTableViewDataSource: UITableViewDataSource {
    var count: Int { get }
    var selectedItems: Set<AnyHashable> { get }
    var handler: ItemsTableViewHandler? { get set }

    func object(at index: Int) -> ItemsTableViewObject?
    /// Stable identifier of the object at given index, used to find the object again after the table changes.
    func identifier(at index: Int) -> AnyHashable?
    /// Current index of the object with given identifier.
    func index(of identifier: AnyHashable) -> Int?
    func tapAction(for indexPath: IndexPath) -> ItemsTableViewHandler.TapAction?
    func createTrailingCellActions(at index: Int) -> [ItemAction]?
    func createContextMenuActions(at index: Int) -> [ItemAction]
}

final class ItemsTableViewHandler: NSObject {
    enum TapAction {
        case metadata(ItemsTableViewObject)
        case note(ItemsTableViewObject)
        case attachment(attachment: Attachment, parentKey: String?)
        case doi(String)
        case url(URL)
        case selectItem(ItemsTableViewObject)
        case deselectItem(ItemsTableViewObject)
    }

    enum DragAndDropAction {
        case moveItems(keys: Set<String>, toKey: String)
        case tagItem(key: String, libraryId: LibraryIdentifier, tags: Set<String>)
    }

    static let cellId = "ItemCell"
    private unowned let tableView: UITableView
    private unowned let delegate: ItemsTableViewHandlerDelegate
    private unowned let dataSource: ItemsTableViewDataSource
    private unowned let dragDropController: DragDropController?
    private let disposeBag: DisposeBag

    private var reloadAnimationsDisabled: Bool

    init(
        tableView: UITableView,
        delegate: ItemsTableViewHandlerDelegate,
        dataSource: ItemsTableViewDataSource,
        dragDropController: DragDropController?
    ) {
        self.tableView = tableView
        self.delegate = delegate
        self.dataSource = dataSource
        self.dragDropController = dragDropController
        reloadAnimationsDisabled = false
        disposeBag = DisposeBag()

        super.init()

        dataSource.handler = self
        setupTableView()
    }

    deinit {
        DDLogInfo("ItemsTableViewHandler deinitialized")
    }

    func attachmentAccessoriesChanged() {
        if tableView.isEditing, !dataSource.selectedItems.isEmpty {
            // Accessories changed by user, reload only selected items
            reloadSelected()
        } else {
            // Otherwise just reload everything
            tableView.reloadData()
        }

        func reloadSelected() {
            guard let indexPathsForSelectedRows = tableView.indexPathsForSelectedRows else { return }
            tableView.reconfigureRows(at: indexPathsForSelectedRows)
        }
    }

    func reloadAll() {
        tableView.reloadData()
    }

    /// Resolves the current index path of the object with given identifier, so that actions created earlier apply to the same object even if rows moved in the meantime.
    private func indexPath(for identifier: AnyHashable) -> IndexPath? {
        return dataSource.index(of: identifier).flatMap({ IndexPath(row: $0, section: 0) })
    }

    private func process(action: ItemAction.Kind, for identifier: AnyHashable, contextualActionCompletion: ItemContextualActionCompletion?) {
        guard let indexPath = indexPath(for: identifier) else {
            contextualActionCompletion?(false)
            return
        }
        delegate.process(action: action, at: indexPath, contextualActionCompletion: contextualActionCompletion)
    }

    private func createContextMenu(for identifier: AnyHashable) -> UIMenu? {
        guard let indexPath = indexPath(for: identifier) else { return nil }
        let actions: [UIAction] = dataSource.createContextMenuActions(at: indexPath.row).map({ action in
            return UIAction(title: action.title, image: action.image, attributes: (action.isDestructive ? .destructive : [])) { [weak self] _ in
                self?.process(action: action.type, for: identifier, contextualActionCompletion: nil)
            }
        })
        return UIMenu(title: "", children: actions)
    }

    private func createSwipeConfiguration(from itemActions: [ItemAction], for identifier: AnyHashable) -> UISwipeActionsConfiguration? {
        guard !tableView.isEditing && delegate.library.metadataEditable else { return nil }
        let actions = itemActions.map({ action -> UIContextualAction in
            var title: String?
            if #unavailable(iOS 26.0.0) {
                title = action.title
            }
            let contextualAction = UIContextualAction(style: (action.isDestructive ? .destructive : .normal), title: title, handler: { [weak self] _, _, completion in
                guard let self else {
                    completion(false)
                    return
                }
                process(action: action.type, for: identifier, contextualActionCompletion: completion)
            })
            contextualAction.image = action.image
            switch action.type {
            case .delete, .trash:
                contextualAction.backgroundColor = .systemRed

            case .duplicate, .restore:
                contextualAction.backgroundColor = .systemBlue

            case .addToCollection, .createParent, .retrieveMetadata, .getStructuredText:
                contextualAction.backgroundColor = .systemOrange

            case .removeFromCollection, .removeFromRecentlyRead:
                contextualAction.backgroundColor = .systemPurple

            case .sort, .filter, .copyCitation, .copyBibliography, .share, .download, .removeDownload, .debugReader:
                break
            }
            return contextualAction
        })
        return UISwipeActionsConfiguration(actions: actions)
    }

    func sourceItemForCell(for key: String) -> UIPopoverPresentationControllerSourceItem {
        return tableView.visibleCells.first(where: { ($0 as? ItemCell)?.key == key }) ?? tableView
    }

    func reload(modifications: [IndexPath], insertions: [IndexPath], deletions: [IndexPath], updateSnapshot: () -> Void, completion: (() -> Void)? = nil) {
        if !delegate.isInViewHierarchy || reloadAnimationsDisabled {
            // If view controller is outside of view hierarchy, performing batch updates with animations will cause a crash (UITableViewAlertForLayoutOutsideViewHierarchy).
            // Simple reload will suffice, animations will not be seen anyway.
            updateSnapshot()
            tableView.reloadData()
            completion?()
            return
        }

        tableView.performBatchUpdates({
            updateSnapshot()
            tableView.deleteRows(at: deletions, with: .automatic)
            tableView.reloadRows(at: modifications, with: .none)
            tableView.insertRows(at: insertions, with: .automatic)
        }, completion: { _ in
            completion?()
        })
    }

    // MARK: - Actions

    /// Disables performing tableView batch reloads. Instead just uses `reloadData()`.
    func disableReloadAnimations() {
        self.reloadAnimationsDisabled = true
    }

    /// Enables performing tableView batch reloads.
    func enableReloadAnimations() {
        self.reloadAnimationsDisabled = false
    }

    func set(editing: Bool, animated: Bool) {
        if editing && tableView.isEditing {
            // End active swipe editing before entering multiple selection mode.
            tableView.setEditing(false, animated: false)
        }
        self.tableView.setEditing(editing, animated: animated)
    }

    func updateCell(key: String, withAccessory accessory: ItemCellModel.Accessory?) {
        guard let cell = tableView.visibleCells.first(where: { ($0 as? ItemCell)?.key == key }) as? ItemCell else { return }
        cell.set(accessory: accessory)
    }

    func updateCell(key: String, withSubtitle subtitle: ItemCellModel.Subtitle?) {
        guard let cell = tableView.visibleCells.first(where: { ($0 as? ItemCell)?.key == key }) as? ItemCell else { return }
        cell.set(subtitle: subtitle)
    }

    /// Performs the tap action of the row with given identifier without the row being tapped. Used by the accessibility "Open item" action.
    /// - returns: `true` if the action was performed.
    func performTapAction(for identifier: AnyHashable) -> Bool {
        guard let indexPath = indexPath(for: identifier), let action = dataSource.tapAction(for: indexPath) else { return false }
        switch action {
        case .attachment, .doi, .metadata, .note, .url:
            return delegate.process(tapAction: action)

        case .selectItem, .deselectItem:
            // Selection actions are returned in editing mode. There VoiceOver selects a row by double tapping it, which goes through `didSelectRowAt`/`didDeselectRowAt`:
            // the table view has already changed the row's selection and the action only syncs the view model with it. Here the row's selection doesn't change,
            // so performing the action would change the view model selection without the table view showing it.
            // The action is checked instead of `tableView.isEditing`, because the table view is also editing while a row shows its swipe actions, and the action
            // follows the view model's editing state.
            return false
        }
    }

    func selectAll() {
        let rows = dataSource.tableView(tableView, numberOfRowsInSection: 0)
        (0..<rows).forEach { row in
            tableView.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .none)
        }
    }

    func deselectAll() {
        tableView.indexPathsForSelectedRows?.forEach({ indexPath in
            tableView.deselectRow(at: indexPath, animated: false)
        })
    }

    // MARK: - Setups

    private func setupTableView() {
        tableView.delegate = self
        tableView.dataSource = self.dataSource
        tableView.dragDelegate = self
        tableView.dropDelegate = self
        if #available(iOS 26.0.0, *) {
            tableView.rowHeight = 68
            tableView.estimatedRowHeight = 68
            tableView.separatorInset = UIEdgeInsets(top: 0, left: 64, bottom: 0, right: 12)
        } else {
            tableView.rowHeight = UITableView.automaticDimension
            tableView.estimatedRowHeight = 60
            tableView.separatorInset = UIEdgeInsets(top: 0, left: 64, bottom: 0, right: 0)
        }
        tableView.allowsMultipleSelectionDuringEditing = true
        // keyboardDismissMode is device based, regardless of horizontal size class.
        tableView.keyboardDismissMode = UIDevice.current.userInterfaceIdiom == .phone ? .interactive : .none
        tableView.shouldGroupAccessibilityChildren = true

        tableView.register(UINib(nibName: "ItemCell", bundle: nil), forCellReuseIdentifier: Self.cellId)
        tableView.tableFooterView = UIView()
    }
}

extension ItemsTableViewHandler: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let action = dataSource.tapAction(for: indexPath) else {
            tableView.deselectRow(at: indexPath, animated: true)
            return
        }
        switch action {
        case .attachment, .doi, .metadata, .note, .url:
            tableView.deselectRow(at: indexPath, animated: true)

        case .selectItem:
            break

        case .deselectItem: // this should never happen
            DDLogError("ItemsTableViewHandler: deselect item action called in didSelectRowAt")
            return
        }
        delegate.process(tapAction: action)
    }

    func tableView(_ tableView: UITableView, accessoryButtonTappedForRowWith indexPath: IndexPath) {
        guard let object = dataSource.object(at: indexPath.row) else { return }
        if object.isNote {
            delegate.process(tapAction: .note(object))
        } else {
            delegate.process(tapAction: .metadata(object))
        }
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        guard tableView.isEditing, let object = dataSource.object(at: indexPath.row) else { return }
        delegate.process(tapAction: .deselectItem(object))
    }

    func tableView(_ tableView: UITableView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        return tableView.isEditing
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard !tableView.isEditing, indexPath.count == 2, let identifier = dataSource.identifier(at: indexPath.row) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ -> UIMenu? in
            return self?.createContextMenu(for: identifier)
        }
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        // Accessibility can query swipe actions for a cell while batch updates are in progress. UIKit then can't resolve the cell's index path and passes `nil`,
        // which is bridged to an empty `IndexPath`. Accessing `row` of such index path traps.
        guard indexPath.count == 2, let identifier = dataSource.identifier(at: indexPath.row) else { return nil }
        return dataSource.createTrailingCellActions(at: indexPath.row).flatMap({ createSwipeConfiguration(from: $0, for: identifier) })
    }
}

extension ItemsTableViewHandler: UITableViewDragDelegate {
    func tableView(_ tableView: UITableView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard let dragDropController, let item = dataSource.object(at: indexPath.row) as? RItem else { return [] }
        let localContext = (session.localContext as? DragDropController.LocalContext) ?? dragDropController.startContext(libraryIdentifier: item.libraryIdentifier)
        session.localContext = localContext
        guard localContext.addToContext(item: item) else { return [] }
        return [dragDropController.dragItem(from: item, localContext: localContext)]
    }

    func tableView(_ tableView: UITableView, itemsForAddingTo session: any UIDragSession, at indexPath: IndexPath, point: CGPoint) -> [UIDragItem] {
        guard let dragDropController,
              let item = dataSource.object(at: indexPath.row) as? RItem,
              let localContext = session.localContext as? DragDropController.LocalContext,
              localContext.addToContext(item: item)
        else { return [] }
        return [dragDropController.dragItem(from: item, localContext: localContext)]
    }
}

extension ItemsTableViewHandler: UITableViewDropDelegate {
    func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        guard let indexPath = coordinator.destinationIndexPath, let object = dataSource.object(at: indexPath.row) else { return }
        switch coordinator.proposal.operation {
        case .copy:
            let key = object.key
            guard let localContext = coordinator.session.localDragSession?.localContext as? DragDropController.LocalContext, !localContext.keys.isEmpty else { break }
            delegate.process(dragAndDropAction: .moveItems(keys: localContext.keys, toKey: key))

        default:
            break
        }
    }

    func tableView(_ tableView: UITableView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UITableViewDropProposal {
        let library = delegate.library
        guard library.metadataEditable,
              let localContext = session.localDragSession?.localContext as? DragDropController.LocalContext,
              localContext.libraryIdentifier == library.identifier,
              !localContext.keys.isEmpty,
              let destinationIndexPath,
              destinationIndexPath.row < dataSource.count,
              let object = dataSource.object(at: destinationIndexPath.row),
              !object.isNote,
              !object.isAttachment,
              !session.items.compactMap({ $0.localObject as? RItem }).contains(where: { $0.rawType != ItemTypes.attachment && $0.rawType != ItemTypes.note })
        else { return UITableViewDropProposal(operation: .forbidden) }
        return UITableViewDropProposal(operation: .copy, intent: .insertIntoDestinationIndexPath)
    }
}
