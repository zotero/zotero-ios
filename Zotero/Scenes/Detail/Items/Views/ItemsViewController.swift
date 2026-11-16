//
//  ItemsViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 20.09.2024.
//  Copyright © 2024 Corporation for Digital Scholarship. All rights reserved.
//

import Combine
import UIKit
import SwiftUI

import CocoaLumberjackSwift
import RealmSwift
import RxSwift
import WebKit

final class ItemsViewController: BaseItemsViewController {
    private let viewModel: ViewModel<ItemsActionHandler>

    private var dataSource: RItemsCollectionViewDataSource!
    private var resultsToken: NotificationToken?
    private var libraryToken: NotificationToken?
    override var library: Library {
        return viewModel.state.library
    }
    override var collection: Collection {
        return viewModel.state.collection
    }
    override var toolbarData: ItemsToolbarController.Data {
        return toolbarData(from: viewModel.state)
    }

    init(
        viewModel: ViewModel<ItemsActionHandler>,
        tagFilterViewModel: ViewModel<TagFilterActionHandler>?,
        controllers: Controllers,
        coordinatorDelegate: (DetailItemsCoordinatorDelegate & DetailNoteEditorCoordinatorDelegate)
    ) {
        self.viewModel = viewModel
        super.init(tagFilterViewModel: tagFilterViewModel, controllers: controllers, coordinatorDelegate: coordinatorDelegate)
        viewModel.process(action: .loadInitialState)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        dataSource = RItemsCollectionViewDataSource(
            viewModel: viewModel,
            fileDownloader: controllers.userControllers?.fileDownloader,
            recognizerController: controllers.userControllers?.recognizerController,
            schemaController: controllers.schemaController
        )
        handler = ItemsCollectionViewHandler(
            collectionView: collectionView,
            delegate: self,
            dataSource: dataSource,
            dragDropController: controllers.userControllers?.dragDropController
        )
        toolbarController = ItemsToolbarController(viewController: self, data: toolbarData, collection: collection, library: library, delegate: self)
        setupBarButtonItems(for: viewModel.state)
        setupFileObservers()
        setupRecognizerObserver()
        setupAppStateObserver()
        setupSettingsObserver()
        observeEditingTraitChanges()

        if let term = viewModel.state.searchTerm, !term.isEmpty {
            navigationItem.searchController?.searchBar.text = term
        }
        if let results = viewModel.state.results {
            startObserving(results: results)
        }

        viewModel
            .stateObservable
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] state in
                self?.update(state: state)
            })
            .disposed(by: disposeBag)

        func setupFileObservers() {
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

            let identifierLookupController = controllers.userControllers?.identifierLookupController
            identifierLookupController?.observable
                .observe(on: MainScheduler.asyncInstance)
                .subscribe(onNext: { [weak self, weak identifierLookupController] update in
                    guard let self, let identifierLookupController else { return }
                    let batchData = ItemsState.IdentifierLookupBatchData(batchData: identifierLookupController.batchData)
                    viewModel.process(action: .updateIdentifierLookup(update: update, batchData: batchData))
                })
                .disposed(by: disposeBag)

            let remoteDownloader = controllers.userControllers?.remoteFileDownloader
            remoteDownloader?.observable
                .observe(on: MainScheduler.asyncInstance)
                .subscribe(onNext: { [weak self, weak remoteDownloader] update in
                    guard let self, let remoteDownloader else { return }
                    let batchData = ItemsState.DownloadBatchData(batchData: remoteDownloader.batchData)
                    viewModel.process(action: .updateRemoteDownload(update: update, batchData: batchData))
                })
                .disposed(by: disposeBag)
        }

        func setupRecognizerObserver() {
            let recognizerController = controllers.userControllers?.recognizerController
            recognizerController?.updates
                .observe(on: MainScheduler.asyncInstance)
                .subscribe(onNext: { [weak viewModel] update in
                    guard let viewModel, case .createParentForItem(let libraryId, let key) = update.task.kind, viewModel.state.library.identifier == libraryId else { return }
                    viewModel.process(action: .updateMetadataRetrieval(itemKey: key, update: update.kind))
                })
                .disposed(by: disposeBag)
        }

        func setupAppStateObserver() {
            NotificationCenter.default
                .rx
                .notification(UIContentSizeCategory.didChangeNotification)
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] _ in
                    guard let self else { return }
                    viewModel.process(action: .clearTitleCache)
                    handler?.reloadAll()
                })
                .disposed(by: disposeBag)
        }

        func setupSettingsObserver() {
            NotificationCenter.default
                .rx
                .notification(.showSubcollectionItemsChanged)
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] _ in
                    guard let self else { return }
                    viewModel.process(action: .applySettings)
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

    deinit {
        DDLogInfo("ItemsViewController deinitialized")
    }

    // MARK: - UI state

    private func update(state: ItemsState) {
        if state.changes.contains(.results), let results = state.results {
            self.startObserving(results: results)
        } else if state.changes.contains(.attachmentsRemoved) {
            handler?.attachmentAccessoriesChanged()
        } else if let itemUpdate = state.updateItem {
            switch itemUpdate.kind {
            case .accessory:
                let accessory = state.itemAccessories[itemUpdate.key].flatMap({ ItemCellModel.createAccessory(from: $0, fileDownloader: controllers.userControllers?.fileDownloader) })
                handler?.updateCell(key: itemUpdate.key, withAccessory: accessory)

            case .subtitle(let subtitle):
                handler?.updateCell(key: itemUpdate.key, withSubtitle: subtitle)
            }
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
        if state.changes.contains(.library) {
            updateTagFilter(filters: state.filters)
        }

        if state.changes.contains(.filters) || state.changes.contains(.batchData) || state.changes.contains(.results) {
            toolbarController?.reloadToolbarItems(for: toolbarData(from: state))
        }

        if let key = state.itemKeyToDuplicate {
            coordinatorDelegate?.showItemDetail(
                for: .duplication(itemKey: key, collectionKey: self.viewModel.state.collection.identifier.key),
                libraryId: self.viewModel.state.library.identifier,
                scrolledToKey: nil,
                animated: true
            )
        }

        if let error = state.error {
            process(error: error, state: state)
        }

        func process(error: ItemsError, state: ItemsState) {
            // Perform additional actions for individual errors if needed
            switch error {
            case .itemMove, .deletion, .deletionFromCollection, .deletionFromRecentlyRead:
                if let snapshot = state.results {
                    dataSource.apply(snapshot: snapshot.freeze())
                }

            case .dataLoading, .collectionAssignment, .noteSaving, .attachmentAdding, .duplicationLoading:
                break
            }

            // Show appropriate message
            coordinatorDelegate?.show(error: error)
        }
    }

    // MARK: - Actions

    override func search(for term: String) {
        self.viewModel.process(action: .search(term))
    }

    private func process(action: ItemAction.Kind, for selectedKeys: Set<String>, button: UIBarButtonItem?, contextualActionCompletion: ItemContextualActionCompletion?) {
        var completed: Bool? = false
        defer {
            if let contextualActionCompletion, let completed {
                contextualActionCompletion(completed)
            }
        }
        switch action {
        case .delete, .restore, .sort, .debugReader, .filter:
            break

        case .addToCollection:
            guard !selectedKeys.isEmpty, let coordinatorDelegate else { return }
            completed = nil
            coordinatorDelegate.showCollectionsPicker(
                in: library,
                cancelled: {
                    contextualActionCompletion?(false)
                },
                completed: { [weak self] collections in
                    self?.viewModel.process(action: .assignItemsToCollections(items: selectedKeys, collections: collections))
                    contextualActionCompletion?(true)
                }
            )

        case .createParent:
            guard let key = selectedKeys.first, case .attachment(let attachment, _) = viewModel.state.itemAccessories[key] else { return }
            coordinatorDelegate?.showItemDetail(
                for: .creation(type: ItemTypes.document, child: attachment, collectionsSource: .fromChildren),
                libraryId: library.identifier,
                scrolledToKey: nil,
                animated: true
            )
            completed = true

        case .retrieveMetadata:
            guard let key = selectedKeys.first,
                  case .attachment(let attachment, let parentKey) = viewModel.state.itemAccessories[key],
                  parentKey == nil,
                  let file = attachment.file as? FileData,
                  file.mimeType == "application/pdf",
                  attachment.location != nil,
                  let downloader = controllers.userControllers?.fileDownloader,
                  let recognizerController = controllers.userControllers?.recognizerController
            else { return }
            let libraryId = library.identifier
            downloader.downloadIfNeeded(attachment: attachment, parentKey: nil) { [weak coordinatorDelegate] result in
                switch result {
                case .success:
                    _ = recognizerController.queue(task: RecognizerController.Task(file: file, kind: .createParentForItem(libraryId: libraryId, key: key)))

                case .failure(let error):
                    coordinatorDelegate?.showAttachmentError(error)
                }
            }
            completed = true

        case .duplicate:
            guard let key = selectedKeys.first else { return }
            viewModel.process(action: .loadItemToDuplicate(key))
            completed = true

        case .removeFromCollection:
            guard !selectedKeys.isEmpty, let coordinatorDelegate else { return }
            completed = nil
            coordinatorDelegate.showRemoveFromCollectionQuestion(
                count: viewModel.state.selectedItems.count,
                cancelAction: {
                    contextualActionCompletion?(false)
                },
                confirmAction: { [weak self] in
                    self?.viewModel.process(action: .deleteItemsFromCollection(selectedKeys))
                    contextualActionCompletion?(true)
                }
            )

        case .trash:
            guard !selectedKeys.isEmpty else { return }
            viewModel.process(action: .trashItems(selectedKeys))
            completed = true

        case .share:
            guard !selectedKeys.isEmpty else { return }
            coordinatorDelegate?.showCiteExport(for: selectedKeys, libraryId: library.identifier, sourceItem: button)
            completed = true

        case .copyBibliography:
            guard !selectedKeys.isEmpty else { return }
            var presenter: UIViewController = self
            if let searchController = navigationItem.searchController, searchController.isActive {
                presenter = searchController
            }
            coordinatorDelegate?.copyBibliography(using: presenter, for: selectedKeys, libraryId: library.identifier, delegate: nil)
            completed = true

        case .copyCitation:
            guard !selectedKeys.isEmpty else { return }
            coordinatorDelegate?.showCitation(using: nil, for: selectedKeys, libraryId: library.identifier, delegate: nil, sourceItem: nil)
            completed = true

        case .download:
            guard !selectedKeys.isEmpty else { return }
            viewModel.process(action: .download(selectedKeys))
            completed = true

        case .removeDownload:
            guard !selectedKeys.isEmpty else { return }
            viewModel.process(action: .removeDownloads(selectedKeys))
            completed = true

        case .removeFromRecentlyRead:
            guard !selectedKeys.isEmpty else { return }
            viewModel.process(action: .removeFromRecentlyRead(selectedKeys))
            completed = true

        case .getStructuredText:
            guard let key = selectedKeys.first,
                  case .attachment(let attachment, let parentKey) = viewModel.state.itemAccessories[key],
                  attachment.supportsStructuredDocumentTextExtraction,
                  let file = attachment.file as? FileData,
                  attachment.location != nil,
                  let downloader = controllers.userControllers?.fileDownloader,
                  let documentWorkerController = controllers.userControllers?.documentWorkerController
            else { return }
            downloader.downloadIfNeeded(attachment: attachment, parentKey: parentKey) { [weak coordinatorDelegate] result in
                switch result {
                case .success:
                    let worker = DocumentWorkerController.Worker(file: file, kind: .oneOff, priority: .default)
                    _ = documentWorkerController.queue(work: .structuredDocumentText, in: worker)

                case .failure(let error):
                    coordinatorDelegate?.showAttachmentError(error)
                }
            }
            completed = true
        }
    }

    override func process(barButtonItemAction: BaseItemsViewController.RightBarButtonItem, sender: UIBarButtonItem) {
        switch barButtonItemAction {
        case .add:
            coordinatorDelegate?.showAddActions(viewModel: viewModel, button: sender)

        case .deselectAll, .selectAll:
            viewModel.process(action: .toggleSelectionState)

        case .done:
            viewModel.process(action: .stopEditing)

        case .emptyTrash:
            break

        case .select:
            viewModel.process(action: .startEditing)
        }
    }

    private func startObserving(results: Results<RItem>) {
        resultsToken = results.observe(keyPaths: RItem.observableKeypathsForItemList, { [weak self] changes in
            guard let self else { return }
            switch changes {
            case .initial(let results):
                dataSource.apply(snapshot: results.freeze())
                updateTagFilter(filters: viewModel.state.filters)

            case .update(let results, let deletions, let insertions, let modifications):
                let frozenResults = results.freeze()
                let correctedModifications = Database.correctedModifications(from: modifications, insertions: insertions, deletions: deletions)
                viewModel.process(action: .updateKeys(items: frozenResults, deletions: deletions, insertions: insertions, modifications: correctedModifications))
                dataSource.apply(snapshot: frozenResults, modifications: modifications, insertions: insertions, deletions: deletions) { [weak self] in
                    guard let self else { return }
                    updateTagFilter(filters: viewModel.state.filters)
                }

            case .error(let error):
                DDLogError("ItemsViewController: could not load results - \(error)")
                viewModel.process(action: .observingFailed)
            }
        })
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

    // MARK: - Helpers

    private func toolbarData(from state: ItemsState) -> ItemsToolbarController.Data {
        return .init(
            isEditing: state.isEditing,
            selectedItems: state.selectedItems,
            filters: state.filters,
            sortType: state.sortType,
            allowsManualSort: state.collection.identifier.allowsManualSort,
            downloadBatchData: state.downloadBatchData,
            remoteDownloadBatchData: state.remoteDownloadBatchData,
            identifierLookupBatchData: state.identifierLookupBatchData,
            showsDocumentWorkerRecorder: controllers.userControllers?.documentWorkerController.recorder != nil,
            itemCount: state.results?.count ?? 0
        )
    }

    private func setupBarButtonItems(for state: ItemsState) {
        if state.isEditing && usesCompactSelectionLayout {
            let selectionItem: RightBarButtonItem = state.selectedItems.count == (state.results?.count ?? 0) ? .deselectAll : .selectAll
            setupLeftBarButtonItem(expectedItem: selectionItem)
            setupRightBarButtonItems(expectedItems: [.done])
        } else {
            setupLeftBarButtonItem(expectedItem: nil)
            setupRightBarButtonItems(expectedItems: rightBarButtonItemTypes(for: state))
        }

        func rightBarButtonItemTypes(for state: ItemsState) -> [RightBarButtonItem] {
            var selectItems = rightBarButtonSelectItemTypes(for: state)
            if state.library.metadataEditable, state.collection.identifier != .custom(.publications) {
                if #available(iOS 26.0, *) {
                    if !state.isEditing {
                        selectItems.insert(.add, at: 0)
                    }
                } else {
                    selectItems.insert(.add, at: 0)
                }
            }
            return selectItems

            func rightBarButtonSelectItemTypes(for state: ItemsState) -> [RightBarButtonItem] {
                if !state.isEditing {
                    return [.select]
                }
                if state.selectedItems.count == (state.results?.count ?? 0) {
                    return [.deselectAll, .done]
                }
                return [.selectAll, .done]
            }
        }
    }
}

extension ItemsViewController: ItemsCollectionViewHandlerDelegate {
    var collectionKey: String? {
        return collection.identifier.key
    }

    var isInViewHierarchy: Bool {
        return view.window != nil
    }

    @discardableResult
    func process(tapAction: ItemsCollectionViewHandler.TapAction) -> Bool {
        resetActiveSearch()

        switch tapAction {
        case .metadata(let object):
            coordinatorDelegate?.showItemDetail(for: .preview(key: object.key), libraryId: viewModel.state.library.identifier, scrolledToKey: nil, animated: true)

        case .attachment(let attachment, let parentKey):
            viewModel.process(action: .openAttachment(attachment: attachment, parentKey: parentKey))

        case .doi(let doi):
            coordinatorDelegate?.show(doi: doi)

        case .url(let url):
            coordinatorDelegate?.show(url: url)

        case .selectItem(let object):
            viewModel.process(action: .selectItem(object.key))

        case .deselectItem(let object):
            viewModel.process(action: .deselectItem(object.key))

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
        guard let object = dataSource.object(at: indexPath.row) else {
            contextualActionCompletion?(false)
            return
        }
        process(action: action, for: [object.key], button: nil, contextualActionCompletion: contextualActionCompletion)
    }

    func process(dragAndDropAction action: ItemsCollectionViewHandler.DragAndDropAction) {
        switch action {
        case .moveItems(let keys, let toKey):
            viewModel.process(action: .moveItems(keys: keys, toItemKey: toKey))

        case .tagItem(let key, let libraryId, let tags):
            viewModel.process(action: .tagItem(itemKey: key, libraryId: libraryId, tagNames: tags))
        }
    }
}

extension ItemsViewController: ItemsToolbarControllerDelegate {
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

extension ItemsViewController: DetailCoordinatorAttachmentProvider {
    func attachment(for key: String, parentKey: String?, libraryId: LibraryIdentifier) -> (Attachment, UIPopoverPresentationControllerSourceItem)? {
        guard let accessory = viewModel.state.itemAccessories[parentKey ?? key], let attachment = accessory.attachment, let handler else { return nil }
        let sourceItem = handler.sourceItemForCell(for: (parentKey ?? key))
        return (attachment, sourceItem)
    }
}
