//
//  TrashViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 18.07.2024.
//  Copyright © 2024 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

final class TrashViewController: BaseItemsViewController {
    private let viewModel: ViewModel<TrashActionHandler>

    private var dataSource: TrashCollectionViewDataSource!
    override var library: Library {
        return viewModel.state.library
    }
    override var collection: Collection {
        return .init(custom: .trash)
    }
    override var toolbarData: ItemsToolbarController.Data {
        return toolbarData(from: viewModel.state)
    }

    init(
        viewModel: ViewModel<TrashActionHandler>,
        tagFilterViewModel: ViewModel<TagFilterActionHandler>?,
        controllers: Controllers,
        coordinatorDelegate: (DetailItemsCoordinatorDelegate & DetailNoteEditorCoordinatorDelegate)
    ) {
        self.viewModel = viewModel
        super.init(tagFilterViewModel: tagFilterViewModel, controllers: controllers, coordinatorDelegate: coordinatorDelegate)
        viewModel.process(action: .loadData)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        dataSource = TrashCollectionViewDataSource(viewModel: viewModel, schemaController: controllers.schemaController, fileDownloader: controllers.userControllers?.fileDownloader)
        handler = ItemsCollectionViewHandler(
            collectionView: collectionView,
            delegate: self,
            dataSource: dataSource,
            dragDropController: controllers.userControllers?.dragDropController
        )
        toolbarController = ItemsToolbarController(viewController: self, data: toolbarData, collection: collection, library: library, delegate: self)
        setupBarButtonItems(for: viewModel.state)
        setupDownloadObserver()
        dataSource.apply(snapshot: viewModel.state.snapshot)
        updateTagFilter(filters: viewModel.state.filters)
        observeEditingTraitChanges()

        viewModel
            .stateObservable
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] state in
                self?.update(state: state)
            })
            .disposed(by: self.disposeBag)

        func setupDownloadObserver() {
            let downloader = controllers.userControllers?.fileDownloader
            downloader?.observable
                .observe(on: MainScheduler.asyncInstance)
                .subscribe(onNext: { [weak self, weak downloader] update in
                    guard let self else { return }
                    process(
                        downloadUpdate: update,
                        toOpen: viewModel.state.attachmentToOpen,
                        downloader: downloader,
                        dataUpdate: { batchData in
                            self.viewModel.process(action: .updateDownload(update: update, batchData: batchData))
                        },
                        attachmentWillOpen: { update in
                            self.viewModel.process(action: .attachmentOpened(update.key))
                        }
                    )
                })
                .disposed(by: disposeBag)

            NotificationCenter.default
                .rx
                .notification(.attachmentFileDeleted)
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] notification in
                    if let notification = notification.object as? AttachmentFileDeletedNotification {
                        self?.viewModel.process(action: .updateAttachments(notification))
                    }
                })
                .disposed(by: disposeBag)
        }

        func observeEditingTraitChanges() {
            guard #available(iOS 26.0, *) else { return }
            registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (controller: Self, _: UITraitCollection) in
                guard controller.viewModel.state.isEditing else { return }
                controller.setupBarButtonItems(for: controller.viewModel.state)
                controller.toolbarController?.createToolbarItems(data: controller.toolbarData)
            }
        }
    }

    // MARK: - Actions

    private func update(state: TrashState) {
        if state.changes.contains(.objects) {
            dataSource.apply(snapshot: state.snapshot)
        } else if let key = state.updateItemKey, let accessory = state.itemDataCache[key]?.accessory {
            dataSource.updateCellAccessory(key: key, itemAccessory: accessory)
        } else if state.changes.contains(.attachmentsRemoved) {
            dataSource.updateAttachmentAccessories()
        }
        if state.changes.contains(.objects) || state.changes.contains(.library) {
            updateTagFilter(filters: state.filters)
        }

        if state.changes.contains(.editing) {
            handler?.set(editing: state.isEditing, animated: true)
            setupBarButtonItems(for: state)
            toolbarController?.createToolbarItems(data: toolbarData(from: state))
        }

        if state.changes.contains(.selectAll) {
            if state.selectedItems.isEmpty {
                handler?.deselectAll()
            } else {
                handler?.selectAll()
            }
        }

        if state.changes.contains(.selection) || state.changes.contains(.library) {
            setupBarButtonItems(for: state)
            toolbarController?.reloadToolbarItems(for: toolbarData(from: state))
        }

        if state.changes.contains(.filters) || state.changes.contains(.batchData) || state.changes.contains(.objects) {
            toolbarController?.reloadToolbarItems(for: toolbarData(from: state))
        }

        if let error = state.error {
            process(error: error, state: state)
        }

        func process(error: ItemsError, state: TrashState) {
            // Perform additional actions for individual errors if needed
            switch error {
            case .itemMove, .deletion, .deletionFromCollection:
                dataSource.apply(snapshot: state.snapshot)

            case .dataLoading, .collectionAssignment, .noteSaving, .attachmentAdding, .duplicationLoading, .deletionFromRecentlyRead:
                break
            }

            // Show appropriate message
            coordinatorDelegate?.show(error: error)
        }
    }

    override func search(for term: String) {
        viewModel.process(action: .search(term))
    }

    private func process(action: ItemAction.Kind, for selectedKeys: Set<TrashKey>, button: UIBarButtonItem?, contextualActionCompletion: ItemContextualActionCompletion?) {
        var completed: Bool? = false
        defer {
            if let contextualActionCompletion, let completed {
                contextualActionCompletion(completed)
            }
        }

        switch action {
        case .createParent, .retrieveMetadata, .duplicate, .trash, .copyBibliography, .copyCitation, .share, .addToCollection, .removeFromCollection, .removeFromRecentlyRead,
             .filter, .sort, .debugReader, .getStructuredText:
            // These actions are not available in trash collection
            break

        case .delete:
            guard !selectedKeys.isEmpty, let coordinatorDelegate else { return }
            completed = nil
            coordinatorDelegate.showDeletionQuestion(
                count: selectedKeys.count,
                confirmAction: { [weak self] in
                    self?.viewModel.process(action: .deleteObjects(selectedKeys))
                    contextualActionCompletion?(true)
                },
                cancelAction: {
                    contextualActionCompletion?(false)
                }
            )

        case .restore:
            guard !selectedKeys.isEmpty else { return }
            viewModel.process(action: .restoreItems(selectedKeys))
            completed = true

        case .download:
            guard !selectedKeys.isEmpty else { return }
            viewModel.process(action: .download(selectedKeys))
            completed = true

        case .removeDownload:
            guard !selectedKeys.isEmpty else { return }
            viewModel.process(action: .removeDownloads(selectedKeys))
            completed = true
        }
    }

    override func process(barButtonItemAction: BaseItemsViewController.RightBarButtonItem, sender: UIBarButtonItem) {
        switch barButtonItemAction {
        case .add:
            break

        case .deselectAll, .selectAll:
            viewModel.process(action: .toggleSelectionState)

        case .done:
            viewModel.process(action: .stopEditing)

        case .emptyTrash:
            viewModel.process(action: .emptyTrash)

        case .select:
            viewModel.process(action: .startEditing)
        }
    }

    // MARK: - Helpers

    private func toolbarData(from state: TrashState) -> ItemsToolbarController.Data {
        return .init(
            isEditing: state.isEditing,
            selectedItems: state.selectedItems,
            filters: state.filters,
            sortType: state.sortType,
            allowsManualSort: true,
            downloadBatchData: nil,
            remoteDownloadBatchData: nil,
            identifierLookupBatchData: .zero,
            showsDocumentWorkerRecorder: controllers.userControllers?.documentWorkerController.recorder != nil,
            itemCount: state.snapshot.count
        )
    }

    private func setupBarButtonItems(for state: TrashState) {
        if state.isEditing && usesCompactSelectionLayout {
            let selectionItem: RightBarButtonItem = state.selectedItems.count == state.snapshot.count ? .deselectAll : .selectAll
            setupLeftBarButtonItem(expectedItem: selectionItem)
            setupRightBarButtonItems(expectedItems: [.done])
        } else {
            setupLeftBarButtonItem(expectedItem: nil)
            setupRightBarButtonItems(expectedItems: rightBarButtonItemTypes(for: state))
        }

        func rightBarButtonItemTypes(for state: TrashState) -> [RightBarButtonItem] {
            let selectItems = rightBarButtonSelectItemTypes(for: state)
            return selectItems + [.emptyTrash]

            func rightBarButtonSelectItemTypes(for state: TrashState) -> [RightBarButtonItem] {
                if !state.isEditing {
                    return [.select]
                }
                if state.selectedItems.count == state.snapshot.count {
                    return [.deselectAll, .done]
                }
                return [.selectAll, .done]
            }
        }
    }

    // MARK: - Filters

    override func tagSelectionDidChange(selected: Set<String>) {
        if selected.isEmpty {
            if let tags = viewModel.state.filters.compactMap({ $0.tags }).first {
                viewModel.process(action: .disableFilter(.tags(tags)))
            }
        } else {
            viewModel.process(action: .enableFilter(.tags(selected)))
        }
    }

    override func downloadsFilterDidChange(enabled: Bool) {
        if enabled {
            viewModel.process(action: .enableFilter(.downloadedFiles))
        } else {
            viewModel.process(action: .disableFilter(.downloadedFiles))
        }
    }
}

extension TrashViewController: ItemsCollectionViewHandlerDelegate {
    var isInViewHierarchy: Bool {
        return view.window != nil
    }

    var collectionKey: String? {
        return nil
    }

    func process(action: ItemAction.Kind, at indexPath: IndexPath, contextualActionCompletion: ItemContextualActionCompletion?) {
        if action == .debugReader {
            guard let tapAction = dataSource.tapAction(for: indexPath) else {
                contextualActionCompletion?(false)
                return
            }
            processDebugReaderAction(tapAction: tapAction) { [weak self] in
                self?.process(tapAction: tapAction)
                contextualActionCompletion?(true)
            }
            return
        }
        guard let key = dataSource.key(at: indexPath.item) else {
            contextualActionCompletion?(false)
            return
        }
        process(action: action, for: [key], button: nil, contextualActionCompletion: contextualActionCompletion)
    }

    @discardableResult
    func process(tapAction action: ItemsCollectionViewHandler.TapAction) -> Bool {
        resetActiveSearch()

        switch action {
        case .metadata(let object):
            guard object is RItem else { return false }
            coordinatorDelegate?.showItemDetail(for: .preview(key: object.key), libraryId: viewModel.state.library.identifier, scrolledToKey: nil, animated: true)

        case .attachment(let attachment, let parentKey):
            viewModel.process(action: .openAttachment(attachment: attachment, parentKey: parentKey))

        case .doi(let doi):
            coordinatorDelegate?.show(doi: doi)

        case .url(let url):
            coordinatorDelegate?.show(url: url)

        case .selectItem(let object):
            viewModel.process(action: .selectItem(trashKey(for: object)))

        case .deselectItem(let object):
            viewModel.process(action: .deselectItem(trashKey(for: object)))

        case .note(let object):
            guard let item = object as? RItem, let note = Note(item: item) else { return false }
            let tags = Array(item.tags.map({ Tag(tag: $0) }))
            coordinatorDelegate?.showNote(library: viewModel.state.library, kind: .edit(key: note.key), text: note.text, tags: tags, parentTitleData: nil, title: note.title, saveCallback: nil)
        }
        return true

        func resetActiveSearch() {
            guard let searchBar = navigationItem.searchController?.searchBar else { return }
            searchBar.resignFirstResponder()
        }

        func trashKey(for object: ItemsCollectionViewObject) -> TrashKey {
            return TrashKey(type: object is RCollection ? .collection : .item, key: object.key)
        }
    }

    func process(dragAndDropAction action: ItemsCollectionViewHandler.DragAndDropAction) {
        switch action {
        case .moveItems:
            // Action not supported in trash
            break

        case .tagItem(let key, let libraryId, let tags):
            viewModel.process(action: .tagItem(itemKey: key, libraryId: libraryId, tagNames: tags))
        }
    }
}

extension TrashViewController: ItemsToolbarControllerDelegate {
    func process(action: ItemAction.Kind, button: UIBarButtonItem) {
        process(action: action, for: viewModel.state.selectedItems, button: button, contextualActionCompletion: nil)
    }

    func showLookup() {
        coordinatorDelegate?.showLookup()
    }

    func showFilters(button: UIBarButtonItem) {
        coordinatorDelegate?.showFilters(filters: viewModel.state.filters, filtersDelegate: self, button: button)
    }

    func sortTypeChanged(_ sortType: ItemsSortType) {
        viewModel.process(action: .setSortType(sortType))
    }

    func downloadsFilterChanged(enabled: Bool) {
        if enabled {
            viewModel.process(action: .enableFilter(.downloadedFiles))
        } else {
            viewModel.process(action: .disableFilter(.downloadedFiles))
        }
    }
}

extension TrashViewController: DetailCoordinatorAttachmentProvider {
    func attachment(for key: String, parentKey: String?, libraryId: LibraryIdentifier) -> (Attachment, UIPopoverPresentationControllerSourceItem)? {
        guard let accessory = viewModel.state.itemDataCache[TrashKey(type: .item, key: parentKey ?? key)]?.accessory, let attachment = accessory.attachment, let handler else { return nil }
        let sourceItem = handler.sourceItemForCell(for: (parentKey ?? key))
        return (attachment, sourceItem)
    }
}
