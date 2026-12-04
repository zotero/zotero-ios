//
//  PDFAnnotationsPreviewHandler.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 24/02/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import PSPDFKit
import RxSwift

final class PDFAnnotationsPreviewHandler {
    private let annotationPreviewController: AnnotationPreviewController
    private let attachmentKey: String
    private let libraryId: LibraryIdentifier
    private let previewCache: NSCache<NSString, UIImage>
    private let disposeBag: DisposeBag

    private weak var annotationProvider: PDFReaderAnnotationProvider?
    private var appearance: Appearance
    private var isObserving = false

    var previewsDidLoad: ((Set<String>) -> Void)?
    var previewsDidDelete: ((Set<String>) -> Void)?

    init(
        annotationPreviewController: AnnotationPreviewController,
        annotationProvider: PDFReaderAnnotationProvider?,
        attachmentKey: String,
        libraryId: LibraryIdentifier,
        appearance: Appearance
    ) {
        self.annotationPreviewController = annotationPreviewController
        self.annotationProvider = annotationProvider
        self.attachmentKey = attachmentKey
        self.libraryId = libraryId
        self.appearance = appearance
        previewCache = NSCache()
        previewCache.totalCostLimit = 1024 * 1024 * 10
        disposeBag = DisposeBag()
    }

    func startObserving() {
        guard !isObserving else { return }
        isObserving = true

        annotationPreviewController
            .observable
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] annotationKey, attachmentKey, appearance, image in
                // Other readers of the same document may render previews in another appearance.
                guard let self, self.attachmentKey == attachmentKey, self.appearance == appearance else { return }
                previewCache.setObject(image, forKey: annotationKey as NSString)
                previewsDidLoad?([annotationKey])
            })
            .disposed(by: disposeBag)

        annotationPreviewController
            .deletionObservable
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] annotationKeys, attachmentKey in
                guard let self, self.attachmentKey == attachmentKey else { return }
                for key in annotationKeys {
                    previewCache.removeObject(forKey: key as NSString)
                }
                previewsDidDelete?(annotationKeys)
            })
            .disposed(by: disposeBag)
    }

    func image(for key: String) -> UIImage? {
        return previewCache.object(forKey: key as NSString)
    }

    func setAppearance(_ appearance: Appearance) {
        guard self.appearance != appearance else { return }
        self.appearance = appearance
        previewCache.removeAllObjects()
    }

    func requestPreviews(keysAndPages: [(String, PageIndex)], notify: Bool) {
        guard !keysAndPages.isEmpty else { return }

        let group = DispatchGroup()
        var loadedKeys: Set<String> = []
        
        for (key, page) in keysAndPages {
            let nsKey = key as NSString
            guard previewCache.object(forKey: nsKey) == nil else { continue }
            
            group.enter()
            annotationPreviewController.preview(for: key, parentKey: attachmentKey, libraryId: libraryId, appearance: appearance) { [weak self] image in
                if let self {
                    if let image {
                        previewCache.setObject(image, forKey: nsKey)
                        loadedKeys.insert(key)
                    } else if let annotation = annotationProvider?.annotation(at: page, with: key), annotation.shouldRenderPreview {
                        // Loads the page's annotations from the database if needed, synchronously on main, like PSPDFKit does when showing a page. This happens
                        // only for missing previews of pages that are not loaded, but can wait for a long database write (e.g. sync). If that causes noticeable
                        // hitches, the preview could be rendered from an annotation read from the database off main, without loading the page.
                        annotationPreviewController.store(for: annotation, parentKey: attachmentKey, libraryId: libraryId, appearance: appearance, notify: notify)
                    }
                }
                group.leave()
            }
        }
        
        guard notify else { return }
        group.notify(queue: .main) { [weak self] in
            guard !loadedKeys.isEmpty else { return }
            self?.previewsDidLoad?(loadedKeys)
        }
    }
}
