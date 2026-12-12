//
//  HtmlEpubSidebarViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 10.02.2025.
//  Copyright © 2025 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

protocol HtmlEpubSidebarDelegate: AnyObject {
    func tableOfContentsSelected(location: [String: Any])
}

class HtmlEpubSidebarViewController: UIViewController {
    enum Tab {
        case annotations
        case outline

        var title: String {
            switch self {
            case .annotations:
                return "Annotations"

            case .outline:
                return "Outline"
            }
        }

        static var sortedTabs: [Tab] {
            return [.annotations, .outline]
        }
    }

    private unowned let viewModel: ViewModel<HtmlEpubReaderActionHandler>
    private let disposeBag: DisposeBag

    private weak var picker: UISegmentedControl!
    private weak var controllerContainer: UIView!
    private weak var currentController: UIViewController?
    private var controllerDisposeBag: DisposeBag?
    weak var parentDelegate: (HtmlEpubReaderContainerDelegate & ReaderAnnotationsDelegate & HtmlEpubSidebarDelegate)?
    weak var coordinatorDelegate: ReaderSidebarCoordinatorDelegate?

    required init?(coder: NSCoder) {
        fatalError()
    }

    init(viewModel: ViewModel<HtmlEpubReaderActionHandler>) {
        self.viewModel = viewModel
        self.disposeBag = DisposeBag()
        super.init(nibName: nil, bundle: nil)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.isHidden = true
        view.backgroundColor = .systemGray6
        definesPresentationContext = true

        setupViews()
        select(tab: .annotations)
    }

    private func select(tab: Tab) {
        guard let index = Tab.sortedTabs.firstIndex(of: tab) else { return }
        picker.selectedSegmentIndex = index
        show(tab: tab)
    }

    private func show(tab: Tab) {
        view.endEditing(true)

        if tab != .annotations {
            // Showing a tab other than annotations, so setting sidebar editing to false, in case annotations were edited previously.
            viewModel.process(action: .setSidebarEditingEnabled(false))
        }

        if let controller = currentController {
            controllerDisposeBag = nil
            controller.willMove(toParent: nil)
            controller.view.removeFromSuperview()
            controller.removeFromParent()
            controller.didMove(toParent: nil)
        }

        let controller: UIViewController
        switch tab {
        case .annotations:
            controller = createAnnotationsController()

        case .outline:
            controller = createToCController()
        }

        controller.view.translatesAutoresizingMaskIntoConstraints = false
        controller.view.setContentHuggingPriority(.defaultLow, for: .vertical)
        controller.willMove(toParent: self)
        addChild(controller)
        view.addSubview(controller.view)
        controller.didMove(toParent: self)
        currentController = controller

        NSLayoutConstraint.activate([
            controllerContainer.topAnchor.constraint(equalTo: controller.view.topAnchor),
            controllerContainer.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor),
            controllerContainer.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            controllerContainer.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor)
        ])

        func createAnnotationsController() -> HtmlEpubAnnotationsViewController {
            let initialState = viewModel.state
            let annotationsViewModel = ViewModel(
                initialState: HtmlEpubAnnotationsState(
                    userId: initialState.userId,
                    username: initialState.username,
                    configuration: ReaderAnnotationsSidebarConfiguration(mergingEnabled: false),
                    source: initialState.annotationsSource,
                    library: initialState.library,
                    appearance: initialState.settings.appearance,
                    interfaceStyle: initialState.interfaceStyle,
                    selectedAnnotationKey: initialState.selectedAnnotationKey,
                    selectedAnnotationCommentActive: initialState.selectedAnnotationCommentActive,
                    sidebarEditingEnabled: initialState.sidebarEditingEnabled,
                    searchTerm: initialState.annotationSearchTerm,
                    filter: initialState.annotationFilter,
                    databaseAnnotations: initialState.databaseAnnotations
                ),
                handler: HtmlEpubAnnotationsActionHandler()
            )
            annotationsViewModel.process(action: .initializeSortedKeys)
            let disposeBag = DisposeBag()
            controllerDisposeBag = disposeBag

            viewModel
                .stateObservable
                .subscribe(onNext: { [weak annotationsViewModel] state in
                    guard let annotationsViewModel else { return }
                    if state.changes.contains(.annotations) {
                        let updatesSelection = state.changes.contains(.selection) && state.selectionFromDocument
                        annotationsViewModel.process(action: .setAnnotations(
                            changedAnnotationKeys: state.changedAnnotationKeys,
                            selectedAnnotationKey: updatesSelection ? state.selectedAnnotationKey : nil,
                            selectionFromDocument: updatesSelection,
                            databaseAnnotations: state.databaseAnnotations,
                            annotationPages: IndexSet()
                        ))
                    } else if state.changes.contains(.selection), state.selectionFromDocument {
                        annotationsViewModel.process(action: .setSelection(
                            selectedAnnotationKey: state.selectedAnnotationKey,
                            selectionFromDocument: state.selectionFromDocument
                        ))
                    }
                    if state.changes.contains(.library) {
                        annotationsViewModel.process(action: .setLibrary(state.library))
                    }
                    if state.changes.contains(.appearance) {
                        annotationsViewModel.process(action: .setAppearance(appearance: state.settings.appearance, interfaceStyle: state.interfaceStyle))
                    }
                })
                .disposed(by: disposeBag)

            annotationsViewModel
                .stateObservable
                .subscribe(onNext: { [weak viewModel] state in
                    guard let viewModel else { return }
                    if state.changes.contains(.activeComment) {
                        viewModel.process(action: .setCommentActive(state.selectedAnnotationCommentActive))
                    }
                    if state.changes.contains(.sidebarEditing) {
                        viewModel.process(action: .setSidebarEditingEnabled(state.sidebarEditingEnabled))
                    }
                    if state.changes.contains(.filter) {
                        viewModel.process(action: .filterAnnotations(searchTerm: state.searchTerm, filter: state.filter))
                    }
                    if state.changes.contains(.selection), state.selectionFromSidebar {
                        if let selectedAnnotationKey = state.selectedAnnotationKey {
                            viewModel.process(action: .selectAnnotationFromSidebar(key: selectedAnnotationKey))
                        } else {
                            viewModel.process(action: .deselectSelectedAnnotation)
                        }
                    }
                    guard let action = state.outgoingAction else { return }
                    switch action {
                    case .setTags(let key, let tags):
                        viewModel.process(action: .setTags(key: key, tags: tags))

                    case .updateAnnotationProperties(let key, let type, let color, let lineWidth, _, _, let highlightText, let highlightFont):
                        // Font size and page label are not supported by HTML/EPUB annotations.
                        viewModel.process(action: .updateAnnotationProperties(
                            key: key,
                            type: type,
                            color: color,
                            lineWidth: lineWidth,
                            highlightText: highlightText,
                            highlightFont: highlightFont
                        ))

                    case .removeAnnotation(let key):
                        viewModel.process(action: .removeAnnotation(key))

                    case .setComment(let key, let comment):
                        viewModel.process(action: .setComment(key: key, comment: comment))

                    case .removeAnnotations(let keys):
                        viewModel.process(action: .removeAnnotations(keys))

                    case .mergeAnnotations:
                        // Merging is not enabled for HTML/EPUB annotations.
                        break
                    }
                })
                .disposed(by: disposeBag)

            let annotationsController = HtmlEpubAnnotationsViewController(viewModel: annotationsViewModel)
            annotationsController.parentDelegate = parentDelegate
            annotationsController.coordinatorDelegate = coordinatorDelegate
            return annotationsController
        }

        func createToCController() -> TableOfContentsViewController<HtmlEpubOutline> {
            let outlines = viewModel.state.outlines.map(HtmlEpubOutline.init)
            let tocState = TableOfContentsState<HtmlEpubOutline>(outlines: outlines, currentOutlineId: viewModel.state.currentOutline?.id)
            let tocViewModel = ViewModel(initialState: tocState, handler: TableOfContentsActionHandler<HtmlEpubOutline>())

            let bag = DisposeBag()
            viewModel.stateObservable
                .observe(on: MainScheduler.instance)
                .subscribe(onNext: { [weak tocViewModel] state in
                    if state.changes.contains(.outline) {
                        tocViewModel?.process(action: .setOutlines(state.outlines.map(HtmlEpubOutline.init)))
                    }
                    if state.changes.contains(.currentOutline) {
                        tocViewModel?.process(action: .setCurrentOutline(state.currentOutline?.id))
                    }
                })
                .disposed(by: bag)
            controllerDisposeBag = bag

            return TableOfContentsViewController<HtmlEpubOutline>(viewModel: tocViewModel, selectionAction: { [weak self] outline in
                guard let self else { return }
                viewModel.process(action: .setCurrentOutline(id: outline.id))
                parentDelegate?.tableOfContentsSelected(location: outline.location)
            })
        }
    }

    private func setupViews() {
        let picker = UISegmentedControl(items: Tab.sortedTabs.map({ $0.title }))
        picker.translatesAutoresizingMaskIntoConstraints = false

        picker.rx.controlEvent(.valueChanged).subscribe(onNext: { [weak self] _ in
            let tab = Tab.sortedTabs[picker.selectedSegmentIndex]
            self?.show(tab: tab)
        })
        .disposed(by: disposeBag)
        view.addSubview(picker)
        self.picker = picker

        let container = UIView()
        container.clipsToBounds = true
        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(container)
        controllerContainer = container

        picker.setContentHuggingPriority(.defaultHigh, for: .vertical)
        container.setContentHuggingPriority(.defaultLow, for: .vertical)

        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            container.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 4),
            picker.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 15),
            view.trailingAnchor.constraint(equalTo: picker.trailingAnchor, constant: 15),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
    }
}
