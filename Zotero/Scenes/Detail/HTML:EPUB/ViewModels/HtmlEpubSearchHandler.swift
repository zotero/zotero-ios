//
//  HtmlEpubSearchHandler.swift
//  Zotero
//
//  Created by Michal Rentka on 13.08.2025.
//  Copyright © 2025 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

final class HtmlEpubSearchHandler {
    private unowned let viewModel: ViewModel<HtmlEpubReaderActionHandler>
    private unowned let documentController: HtmlEpubDocumentViewController
    private let disposeBag: DisposeBag
    /// Result the user picked in the app, until the reader reports it as its position. Older readers never report it for
    /// EPUB, so it stays the app's choice then.
    private var pendingIndex: Int?
    weak var delegate: DocumentSearchDataSourceDelegate?

    init(viewModel: ViewModel<HtmlEpubReaderActionHandler>, documentController: HtmlEpubDocumentViewController) {
        self.viewModel = viewModel
        self.documentController = documentController
        disposeBag = DisposeBag()

        viewModel.stateObservable
            .subscribe(onNext: { [weak self] state in
                self?.process(state: state)
            })
            .disposed(by: disposeBag)
    }

    private func process(state: HtmlEpubReaderState) {
        guard state.changes.contains(.searchResults) else { return }
        if let pendingIndex, pendingIndex == state.documentSearchIndex {
            // From now on the reader's position is up to date, including when results from more sections come in.
            self.pendingIndex = nil
        }
        delegate?.stopSearchLoadingIndicator()
        delegate?.set(footer: L10n.Pdf.Search.matches(state.documentSearchResults.count))
        delegate?.dataChanged()
    }
}

extension HtmlEpubSearchHandler: DocumentSearchHandler {
    var count: Int {
        return viewModel.state.documentSearchResults.count
    }

    var isEmpty: Bool {
        return viewModel.state.documentSearchResults.isEmpty
    }

    var currentIndex: Int? {
        // Until the user picks a result, the reader's position is the result closest to where the search started.
        return pendingIndex ?? viewModel.state.documentSearchIndex
    }

    func startIndex(for direction: DocumentSearchViewController.Direction) -> Int {
        switch direction {
        case .next:
            return 0

        case .previous:
            return count - 1
        }
    }

    func result(at index: Int) -> DocumentSearchResult? {
        guard index < viewModel.state.documentSearchResults.count else { return nil }
        return viewModel.state.documentSearchResults[index]
    }

    func search(for string: String) {
        pendingIndex = nil
        if string.isEmpty {
            documentController.clearSearch()
            delegate?.stopSearchLoadingIndicator()
            viewModel.process(action: .searchDocument(""))
            delegate?.set(footer: nil)
            return
        }

        delegate?.startSearchLoadingIndicator()
        viewModel.process(action: .searchDocument(string))
    }

    func select(index: Int) {
        pendingIndex = index
        documentController.selectSearchResult(index: index)
    }

    func cancel() {
    }
}
