//
//  HtmlEpubAnnotationsViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 05.10.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

class HtmlEpubAnnotationsViewController: UIViewController {
    private static let cellId = "AnnotationCell"
    private let viewModel: ViewModel<HtmlEpubAnnotationsActionHandler>
    private let updateQueue: DispatchQueue
    private let disposeBag: DisposeBag

    private weak var tableView: UITableView!
    private weak var toolbarContainer: UIView!
    private weak var toolbar: UIToolbar!
    private weak var deleteBarButton: UIBarButtonItem?
    private var dataSource: TableViewDiffableDataSource<Int, String>!
    private var searchController: UISearchController!
    private var didAppear = false
    weak var coordinatorDelegate: ReaderSidebarCoordinatorDelegate?
    weak var parentDelegate: (HtmlEpubReaderContainerDelegate & ReaderAnnotationsDelegate)?

    init(viewModel: ViewModel<HtmlEpubAnnotationsActionHandler>) {
        self.viewModel = viewModel
        updateQueue = DispatchQueue(label: "org.zotero.HtmlEpubAnnotationsViewController.UpdateQueue")
        disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .systemGray6
        setupViews()
        setupSearchController(text: viewModel.state.searchTerm)
        setupDataSource()
        setupObserving()
        let filterOn = viewModel.state.filter != nil
        setupToolbar(
            filterEnabled: viewModel.state.isFilterAvailable || filterOn,
            filterOn: filterOn,
            editingEnabled: viewModel.state.sidebarEditingEnabled,
            deletionEnabled: viewModel.state.deletionEnabled
        )

        func setupObserving() {
            viewModel.stateObservable
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak self] state in
                    self?.update(state: state)
                })
                .disposed(by: disposeBag)
        }

        func setupSearchController(text: String?) {
            let insets = UIEdgeInsets(
                top: PDFReaderLayout.searchBarVerticalInset,
                left: PDFReaderLayout.annotationLayout.horizontalInset,
                bottom: PDFReaderLayout.searchBarVerticalInset - PDFReaderLayout.cellSelectionLineWidth,
                right: PDFReaderLayout.annotationLayout.horizontalInset
            )

            var frame = tableView.frame
            frame.size.height = 65

            let searchBar = SearchBar(frame: frame, insets: insets, cornerRadius: 10)
            searchBar.set(text: text)
            searchBar.text
                .observe(on: MainScheduler.instance)
                .skip(1)
                .debounce(.milliseconds(150), scheduler: MainScheduler.instance)
                .subscribe(onNext: { [weak self] text in
                    self?.viewModel.process(action: .setSearchTerm(text))
                })
                .disposed(by: disposeBag)
            tableView.tableHeaderView = searchBar
        }

        func setupViews() {
            let tableView = UITableView(frame: self.view.bounds, style: .plain)
            tableView.translatesAutoresizingMaskIntoConstraints = false
            tableView.delegate = self
            tableView.separatorStyle = .none
            tableView.backgroundColor = .systemGray6
            tableView.backgroundView?.backgroundColor = .systemGray6
            tableView.register(AnnotationCell.self, forCellReuseIdentifier: Self.cellId)
            tableView.allowsMultipleSelectionDuringEditing = true
            view.addSubview(tableView)
            self.tableView = tableView

            let toolbarContainer = UIView()
            toolbarContainer.isHidden = !viewModel.state.library.metadataEditable
            toolbarContainer.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(toolbarContainer)
            self.toolbarContainer = toolbarContainer

            let toolbar = UIToolbar()
            toolbarContainer.backgroundColor = toolbar.backgroundColor
            toolbar.translatesAutoresizingMaskIntoConstraints = false
            toolbarContainer.addSubview(toolbar)
            self.toolbar = toolbar

            NSLayoutConstraint.activate([
                view.safeAreaLayoutGuide.topAnchor.constraint(equalTo: tableView.topAnchor),
                tableView.bottomAnchor.constraint(equalTo: toolbarContainer.topAnchor),
                view.safeAreaLayoutGuide.leadingAnchor.constraint(equalTo: tableView.leadingAnchor),
                view.safeAreaLayoutGuide.trailingAnchor.constraint(equalTo: tableView.trailingAnchor),
                toolbarContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                toolbarContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                toolbarContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                toolbar.topAnchor.constraint(equalTo: toolbarContainer.topAnchor),
                toolbar.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
                toolbar.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
                toolbar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
            ])
        }

        func setupDataSource() {
            dataSource = TableViewDiffableDataSource(tableView: tableView, cellProvider: { [weak self] tableView, indexPath, key in
                let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellId, for: indexPath)

                if let self, let cell = cell as? AnnotationCell, let annotation = viewModel.state.annotation(for: key) {
                    cell.contentView.backgroundColor = self.view.backgroundColor
                    setup(cell: cell, with: annotation, state: viewModel.state)
                }

                return cell
            })

            dataSource.canEditRow = { _ in
                return true
            }
            dataSource.commitEditingStyle = { [weak self] editingStyle, indexPath in
                guard let self, !viewModel.state.sidebarEditingEnabled && editingStyle == .delete, let key = dataSource.itemIdentifier(for: indexPath) else { return }
                viewModel.process(action: .send(.removeAnnotation(key)))
            }
        }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)

        guard !didAppear else { return }
        didAppear = true
        guard !viewModel.state.allKeys.isEmpty else { return }
        // Annotations are first listed once the table view is laid out, so that the selection the sidebar was created with can be scrolled to.
        let focusedKey = viewModel.state.focusOnSelectionIfNeeded ? viewModel.state.selectedAnnotationKey : nil
        updateUI(state: viewModel.state, animatedDifferences: false) { [weak self] in
            guard let self, let focusedKey, viewModel.state.selectedAnnotationKey == focusedKey, let indexPath = dataSource.indexPath(for: focusedKey) else { return }
            tableView.selectRow(at: indexPath, animated: false, scrollPosition: .middle)
        }
    }

    private func setup(cell: AnnotationCell, with annotation: HtmlEpubDatabaseAnnotation, state: HtmlEpubAnnotationsState) {
        let selected = annotation.key == state.selectedAnnotationKey
        let text: NSAttributedString?
        let comment: AnnotationView.Comment?

        // Annotation text
        switch annotation.type {
        case .highlight, .underline:
            text = parentDelegate?.parseAndCacheIfNeededAttributedText(for: annotation, with: state.textFont)

        case .note, .image, .ink, .freeText:
            text = nil
        }
        // Annotation comment
        switch annotation.type {
        case .note, .highlight, .image, .underline:
            let attributedString = parentDelegate?.parseAndCacheIfNeededAttributedComment(for: annotation) ?? NSAttributedString()
            comment = .init(attributedString: attributedString, isActive: state.selectedAnnotationCommentActive)

        case .ink, .freeText:
            comment = nil
        }

        let reconfiguringForSameAnnotation = annotation.key == cell.key
        cell.setup(
            with: annotation,
            text: text,
            comment: comment,
            selected: selected,
            availableWidth: PDFReaderLayout.sidebarWidth,
            library: state.library,
            isEditing: state.sidebarEditingEnabled,
            currentUserId: state.userId
        )
        if !reconfiguringForSameAnnotation {
            let actionSubscription = cell.actionPublisher.subscribe(onNext: { [weak self] action in
                self?.perform(action: action, annotationKey: annotation.key)
            })
            _ = cell.disposeBag?.insert(actionSubscription)
        }
        // Otherwise, reconfigured cells do not have their prepareForReuse method called, so observing is already set up.
    }

    private func update(state: HtmlEpubAnnotationsState) {
        let isVisible = parentDelegate?.isSidebarVisible ?? false
        reloadIfNeeded(for: state, isVisible: isVisible) { [weak self] in
            guard let self else { return }

            if state.focusOnSelectionIfNeeded, let key = state.selectedAnnotationKey, let indexPath = dataSource.indexPath(for: key) {
                tableView.selectRow(at: indexPath, animated: isVisible, scrollPosition: .middle)
            }
            if state.changes.contains(.sidebarEditingSelection) {
                deleteBarButton?.isEnabled = state.deletionEnabled
            }
            if state.changes.contains(.filter) || state.changes.contains(.annotations) || state.changes.contains(.sidebarEditing) {
                let filterOn = state.filter != nil
                setupToolbar(
                    filterEnabled: state.isFilterAvailable || filterOn,
                    filterOn: filterOn,
                    editingEnabled: state.sidebarEditingEnabled,
                    deletionEnabled: state.deletionEnabled
                )
            }
        }

        /// Reloads tableView if needed, based on new state. Calls completion either when reloading finished or when there was no reload.
        /// - parameter state: Current state.
        /// - parameter completion: Called after reload was performed or even if there was no reload.
        func reloadIfNeeded(for state: HtmlEpubAnnotationsState, isVisible: Bool, completion: @escaping () -> Void) {
            if state.changes.contains(.sidebarEditing) {
                tableView.setEditing(state.sidebarEditingEnabled, animated: isVisible)
            }

            if state.changes.contains(.library) {
                updateQueue.async { [weak self] in
                    guard let self, !dataSource.snapshot().sectionIdentifiers.isEmpty else { return }
                    var snapshot = dataSource.snapshot()
                    snapshot.reloadSections(snapshot.sectionIdentifiers)
                    dataSource.apply(snapshot, animatingDifferences: isVisible, completion: completion)
                }
                return
            }

            if state.changes.contains(.annotations) {
                updateUI(state: state, animatedDifferences: isVisible, completion: completion)
                return
            }

            if state.changes.contains(.selection) || state.changes.contains(.activeComment) {
                var keys = state.updatedAnnotationKeys ?? []
                if let key = state.selectedAnnotationKey, !keys.contains(key) {
                    keys.append(key)
                }
                if !keys.isEmpty {
                    let keysToReconfigure = keys
                    updateQueue.async { [weak self] in
                        guard let self else { return }
                        var snapshot = dataSource.snapshot()
                        // Filter any item identifiers not existing already in the snapshot. These will be added in a subsequent update.
                        let existingKeys = keysToReconfigure.filter({ snapshot.itemIdentifiers.contains($0) })
                        if !existingKeys.isEmpty {
                            snapshot.reconfigureItems(existingKeys)
                        }
                        dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
                            guard let self else { return }
                            focusSelectedCell()
                            completion()
                        }
                    }
                    return
                }
            }

            completion()
        }
    }

    private func updateUI(state: HtmlEpubAnnotationsState, animatedDifferences: Bool = true, completion: (() -> Void)? = nil) {
        updateQueue.async { [weak self] in
            guard let self else { return }
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(Array(state.sortedKeys))
            if let keys = state.updatedAnnotationKeys?.filter({ snapshot.itemIdentifiers.contains($0) }), !keys.isEmpty {
                snapshot.reconfigureItems(keys)
            }
            dataSource.apply(snapshot, animatingDifferences: animatedDifferences, completion: completion)
        }
    }

    private func perform(action: AnnotationView.Action, annotationKey: String) {
        let state = viewModel.state

        guard state.library.metadataEditable, let annotation = state.annotation(for: annotationKey) else { return }

        switch action {
        case .tags:
            guard annotation.isAuthor(currentUserId: state.userId) else { return }
            let selected = Set(annotation.tags.map({ $0.name }))
            coordinatorDelegate?.showTagPicker(
                libraryId: state.library.identifier,
                selected: selected,
                userInterfaceStyle: viewModel.state.appearance.userInterfaceStyle,
                picked: { [weak self] tags in
                    self?.viewModel.process(action: .send(.setTags(key: annotation.key, tags: tags)))
                }
            )

        case .options(let sender):
            guard let sender else { return }
            let key = annotation.key
            coordinatorDelegate?.showCellOptions(
                for: annotation,
                userId: viewModel.state.userId,
                library: viewModel.state.library,
                highlightFont: viewModel.state.textFont,
                allowsPageLabelEditing: viewModel.state.allowsPageLabelEditing,
                sender: sender,
                userInterfaceStyle: viewModel.state.appearance.userInterfaceStyle,
                saveAction: { [weak self] data in
                    self?.viewModel.process(action: .send(.updateAnnotationProperties(
                        key: key,
                        type: data.type,
                        color: data.color,
                        lineWidth: data.lineWidth,
                        fontSize: data.fontSize ?? 0,
                        pageLabel: data.pageLabel,
                        highlightText: data.highlightText,
                        highlightFont: data.highlightFont
                    )))
                },
                deleteAction: { [weak self] in
                    self?.viewModel.process(action: .send(.removeAnnotation(key)))
                }
            )

        case .setComment(let comment):
            viewModel.process(action: .send(.setComment(key: annotation.key, comment: comment)))

        case .reloadHeight:
            reconfigureSelectedCellIfAny()

        case .setCommentActive(let isActive):
            viewModel.process(action: .setCommentActive(isActive))

        case .done:
            break // Done button doesn't appear here
        }

        func reconfigureSelectedCellIfAny() {
            guard let key = viewModel.state.selectedAnnotationKey else { return }
            updateQueue.async { [weak self] in
                guard let self else { return }
                var snapshot = dataSource.snapshot()
                guard snapshot.itemIdentifiers.contains(key) else { return }
                snapshot.reconfigureItems([key])
                dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
                    self?.focusSelectedCell()
                }
            }
        }
    }

    /// Scrolls to selected cell if it's not visible.
    private func focusSelectedCell() {
        guard !viewModel.state.sidebarEditingEnabled, let indexPath = tableView.indexPathForSelectedRow else { return }

        let cellFrame = tableView.rectForRow(at: indexPath)
        let cellBottom = cellFrame.maxY - tableView.contentOffset.y
        let tableViewBottom = tableView.superview!.bounds.maxY - tableView.contentInset.bottom
        let safeAreaTop = tableView.superview!.safeAreaInsets.top

        // Scroll either when cell bottom is below keyboard or cell top is not visible on screen
        if cellBottom > tableViewBottom || cellFrame.minY < (safeAreaTop + tableView.contentOffset.y) {
            // Scroll to top if cell is smaller than visible screen, so that it's fully visible, otherwise scroll to bottom.
            let position: UITableView.ScrollPosition = cellFrame.height + safeAreaTop < tableViewBottom ? .top : .bottom
            tableView.scrollToRow(at: indexPath, at: position, animated: false)
        }
    }

    private func setupToolbar(filterEnabled: Bool, filterOn: Bool, editingEnabled: Bool, deletionEnabled: Bool) {
        if !filterEnabled {
            dismissFilterPopupIfNeeded()
        }
        guard !toolbarContainer.isHidden else { return }

        var items: [UIBarButtonItem] = [.flexibleSpace()]

        if editingEnabled {
            let delete = UIBarButtonItem(title: L10n.delete)
            delete.tintColor = Asset.Colors.zoteroBlue.color
            delete.isEnabled = deletionEnabled
            delete.rx.tap
                .subscribe(onNext: { [weak self] _ in
                    guard let self, viewModel.state.sidebarEditingEnabled else { return }
                    viewModel.process(action: .removeSelectedAnnotations)
                })
                .disposed(by: disposeBag)
            items.append(delete)
            deleteBarButton = delete
        } else if filterEnabled {
            deleteBarButton = nil

            let filterImageName = filterOn ? "line.horizontal.3.decrease.circle.fill" : "line.horizontal.3.decrease.circle"
            let filter = UIBarButtonItem(image: UIImage(systemName: filterImageName))
            filter.tintColor = Asset.Colors.zoteroBlue.color
            filter.rx.tap
                .subscribe(onNext: { [weak self, weak filter] _ in
                    guard let self, let filter else { return }
                    showFilterPopup(from: filter)
                })
                .disposed(by: disposeBag)
            items.insert(filter, at: 0)
        }

        let select = UIBarButtonItem(title: (editingEnabled ? L10n.done : L10n.select))
        select.tintColor = Asset.Colors.zoteroBlue.color
        select.rx.tap
            .subscribe(onNext: { [weak self] _ in
                self?.viewModel.process(action: .setSidebarEditingEnabled(!editingEnabled))
            })
            .disposed(by: disposeBag)
        items.append(select)

        toolbar.items = items

        /// Closes the filter popup when the filter button is removed, e.g. after a cleared filter left nothing to filter by, as the popup is anchored to it.
        func dismissFilterPopupIfNeeded() {
            guard let presented = navigationController?.presentedViewController as? UINavigationController,
                  presented.viewControllers.first is AnnotationsFilterViewController
            else { return }
            presented.presentingViewController?.dismiss(animated: true)
        }
    }

    private func showFilterPopup(from barButton: UIBarButtonItem) {
        let state = viewModel.state
        var colors: Set<String> = []
        // Tags are collected by name, as on desktop, so that a tag which is manual on one annotation and automatic on another is offered once.
        var tagsById: [Tag.ID: Tag] = [:]

        if let databaseAnnotations = state.databaseAnnotations {
            let listedKeys = Set(state.allKeys)
            for item in databaseAnnotations where listedKeys.contains(item.key) {
                guard let annotation = HtmlEpubDatabaseAnnotation(item: item) else { continue }
                colors.insert(annotation.color)
                for tag in annotation.tags where tagsById[tag.id] == nil {
                    tagsById[tag.id] = tag
                }
            }
        }
        // Selected colors and tags are offered until they are deselected, even if no annotation has them anymore.
        if let filter = state.filter {
            colors.formUnion(filter.colors)
            for tag in filter.tags where tagsById[tag.id] == nil {
                tagsById[tag.id] = tag
            }
        }

        let sortedTags = tagsById.values.sorted(by: { lTag, rTag -> Bool in
            if lTag.color.isEmpty == rTag.color.isEmpty {
                return lTag.name.localizedCaseInsensitiveCompare(rTag.name) == .orderedAscending
            }
            if !lTag.color.isEmpty && rTag.color.isEmpty {
                return true
            }
            return false
        })
        var sortedColors: [String] = []
        AnnotationsConfig.allColors.forEach { color in
            if colors.contains(color) {
                sortedColors.append(color)
            }
        }

        coordinatorDelegate?.showFilterPopup(
            from: barButton,
            filter: state.filter,
            availableColors: sortedColors,
            availableTags: sortedTags,
            userInterfaceStyle: state.appearance.userInterfaceStyle,
            completed: { [weak self] filter in
                self?.viewModel.process(action: .setFilter(filter))
            }
        )
    }
}

extension HtmlEpubAnnotationsViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let key = dataSource.itemIdentifier(for: indexPath) else { return }
        if viewModel.state.sidebarEditingEnabled {
            viewModel.process(action: .selectAnnotationDuringEditing(key))
        } else {
            viewModel.process(action: .setSelection(selectedAnnotationKey: key, selectionFromDocument: false))
        }
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        guard viewModel.state.sidebarEditingEnabled, let key = dataSource.itemIdentifier(for: indexPath) else { return }
        viewModel.process(action: .deselectAnnotationDuringEditing(key))
    }
    
    func tableView(_ tableView: UITableView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        return tableView.isEditing
    }
}
