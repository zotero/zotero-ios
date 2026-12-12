//
//  HtmlEpubCoordinator.swift
//  Zotero
//
//  Created by Michal Rentka on 28.09.2023.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import SafariServices
import SwiftUI
import UIKit

import CocoaLumberjackSwift
import RxSwift

protocol HtmlEpubReaderCoordinatorDelegate: ReaderCoordinatorDelegate, ReaderSidebarCoordinatorDelegate, ReadAloudCoordinatorDelegate {
    func showDocumentChangedAlert(completed: @escaping () -> Void)
    func show(url: URL)
    func showSearch(
        viewModel: ViewModel<HtmlEpubReaderActionHandler>,
        documentController: HtmlEpubDocumentViewController,
        text: String?,
        sender: UIBarButtonItem,
        userInterfaceStyle: UIUserInterfaceStyle
    )
}

final class HtmlEpubCoordinator: ReaderCoordinator {
    weak var parentCoordinator: Coordinator?
    var childCoordinators: [Coordinator]
    weak var navigationController: UINavigationController?
    var searchController: DocumentSearchViewController?

    private let key: String
    private let parentKey: String?
    private let libraryId: LibraryIdentifier
    private let url: URL
    private let readerURL: URL?
    private let preselectedAnnotationKey: String?
    private let kind: HtmlEpubReaderState.Kind
    private let pageRegionRenderer: PDFPageRegionRenderer?
    private let sourceContext: ReadingModeSourceContext?
    unowned let controllers: Controllers
    let remoteVoicesController: RemoteVoicesController
    private let disposeBag: DisposeBag

    init(
        key: String,
        parentKey: String?,
        libraryId: LibraryIdentifier,
        url: URL,
        readerURL: URL?,
        preselectedAnnotationKey: String?,
        kind: HtmlEpubReaderState.Kind = .document,
        pageRegionRenderer: PDFPageRegionRenderer? = nil,
        sourceContext: ReadingModeSourceContext? = nil,
        navigationController: NavigationViewController,
        controllers: Controllers
    ) {
        self.kind = kind
        self.pageRegionRenderer = pageRegionRenderer
        self.sourceContext = sourceContext
        self.key = key
        self.parentKey = parentKey
        self.libraryId = libraryId
        self.url = url
        self.readerURL = readerURL
        self.preselectedAnnotationKey = preselectedAnnotationKey
        self.navigationController = navigationController
        self.controllers = controllers
        remoteVoicesController = RemoteVoicesController(apiClient: controllers.apiClient)
        childCoordinators = []
        disposeBag = DisposeBag()

        navigationController.dismissHandler = { [weak self] in
            guard let self else { return }
            parentCoordinator?.childDidFinish(self)
        }
    }

    deinit {
        DDLogInfo("HtmlEpubCoordinator: deinitialized")
    }

    func start(animated: Bool) {
        let username = Defaults.shared.username
        guard let userControllers = controllers.userControllers,
              let userId = controllers.sessionController.sessionData?.userId,
              !username.isEmpty,
              let parentNavigationController = parentCoordinator?.navigationController
        else { return }

        let dbStorage = userControllers.dbStorage
        // Reading mode shares the settings of the reader which opened it.
        let settings = sourceContext.map({ HtmlEpubSettings(appearance: $0.appearance) }) ?? Defaults.shared.htmlEpubSettings
        let handler = HtmlEpubReaderActionHandler(
            dbStorage: dbStorage,
            schemaController: controllers.schemaController,
            htmlAttributedStringConverter: controllers.htmlAttributedStringConverter,
            dateParser: controllers.dateParser,
            fileStorage: controllers.fileStorage,
            idleTimerController: controllers.idleTimerController,
            lastReadWatcher: userControllers.lastReadWatcher
        )
        let state = HtmlEpubReaderState(
            readerURL: readerURL,
            kind: kind,
            initialPageIndex: sourceContext?.initialPageIndex,
            url: url,
            key: key,
            parentKey: parentKey,
            title: try? dbStorage.perform(request: ReadFilenameDbRequest(libraryId: libraryId, key: key), on: .main),
            preselectedAnnotationKey: preselectedAnnotationKey ?? sourceContext?.selectedAnnotationKey,
            settings: settings,
            libraryId: libraryId,
            userId: userId,
            username: username,
            interfaceStyle: sourceContext?.interfaceStyle ??
                (settings.appearance == .automatic ? parentNavigationController.view.traitCollection.userInterfaceStyle : settings.appearance.userInterfaceStyle)
        )
        let controller = HtmlEpubReaderViewController(
            viewModel: ViewModel(initialState: state, handler: handler),
            compactSize: UIDevice.current.isCompactWidth(size: parentNavigationController.view.frame.size),
            dbStorage: dbStorage,
            documentWorkerController: userControllers.documentWorkerController,
            speechPlaybackOwnership: controllers.speechPlaybackOwnership,
            remoteVoicesController: remoteVoicesController,
            documentPreviewController: controllers.documentPreviewController,
            pageRegionRenderer: pageRegionRenderer,
            sourceContext: sourceContext
        )
        controller.coordinatorDelegate = self
        // In standalone reading mode there is no document to switch back to, so turning reading mode off closes the
        // reader and returns to the reader of the source document.
        controller.onCloseStandaloneReadingMode = { [weak self] in
            self?.navigationController?.presentingViewController?.dismiss(animated: false)
        }
        navigationController?.setViewControllers([controller], animated: false)
    }
}

extension HtmlEpubCoordinator: HtmlEpubReaderCoordinatorDelegate {
    func showSearch(
        viewModel: ViewModel<HtmlEpubReaderActionHandler>,
        documentController: HtmlEpubDocumentViewController,
        text: String?,
        sender: UIBarButtonItem,
        userInterfaceStyle: UIUserInterfaceStyle
    ) {
        showSearch(text: text, sender: sender, userInterfaceStyle: userInterfaceStyle) {
            HtmlEpubSearchHandler(viewModel: viewModel, documentController: documentController)
        }
    }

    func showDocumentChangedAlert(completed: @escaping () -> Void) {
        let controller = UIAlertController(title: L10n.warning, message: L10n.Errors.Pdf.documentChanged, preferredStyle: .alert)
        controller.addAction(UIAlertAction(title: L10n.ok, style: .cancel, handler: { _ in completed() }))
        navigationController?.present(controller, animated: true)
    }

    func show(url: URL) {
        (parentCoordinator as? DetailCoordinator)?.show(url: url)
    }
}
