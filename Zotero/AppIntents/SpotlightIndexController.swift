//
//  SpotlightIndexController.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import AppIntents
import Combine
import CoreSpotlight
import UIKit

import CocoaLumberjackSwift
import RxCocoa
import RxSwift

/// Adds My Library to the Spotlight index, which is also used by Siri.
@available(iOS 18.0, *)
@MainActor
final class SpotlightIndexController {
    /// Increment when indexed content changes, so that the library is indexed again.
    private static let version = 1
    private static let batchSize = 100
    /// Sync starts shortly after the app enters foreground.
    private static let startDelay: RxTimeInterval = .seconds(3)

    /// Content of the index is available only while the device is unlocked, same as for intents.
    private let index = CSSearchableIndex(name: "org.zotero.MyLibrary", protectionClass: .complete)
    private unowned let controllers: Controllers
    private unowned let session: IntentSession
    private var sessionCancellable: AnyCancellable?
    private var disposeBag = DisposeBag()
    /// The index can't be modified by multiple tasks at a time, so each task waits for the previous one.
    private var task: Task<Void, Never>?

    init(controllers: Controllers, session: IntentSession) {
        self.controllers = controllers
        self.session = session
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        sessionCancellable = controllers.userInitialized.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateSession()
        }
    }

    private func updateSession() {
        disposeBag = DisposeBag()
        guard let userControllers = controllers.userControllers else {
            clear()
            return
        }

        let center = NotificationCenter.default.rx
        let isInForeground = Observable.merge(
            center.notification(UIApplication.willEnterForegroundNotification).map({ _ in true }),
            center.notification(UIApplication.didEnterBackgroundNotification).map({ _ in false })
        )
        .startWith(UIApplication.shared.applicationState != .background)
        .share(replay: 1)

        isInForeground
            .filter({ !$0 })
            .subscribe(onNext: { [weak self] _ in
                self?.task?.cancel()
            })
            .disposed(by: disposeBag)

        Observable.combineLatest(isInForeground, userControllers.syncScheduler.inProgress)
            .map({ $0 && !$1 })
            .debounce(Self.startDelay, scheduler: MainScheduler.instance)
            .filter({ $0 })
            .subscribe(onNext: { [weak self] _ in
                self?.indexLibraryIfNeeded()
            })
            .disposed(by: disposeBag)
    }

    private func clear() {
        run { controller in
            try await controller.index.deleteAllSearchableItems()
        }
    }

    private func indexLibraryIfNeeded() {
        let state = Data("\(Self.version):\(Defaults.shared.userId)".utf8)
        run { controller in
            guard await controller.lastState() != state else { return }
            DDLogInfo("SpotlightIndexController: index library")
            let start = Date()
            try await controller.index.deleteAllSearchableItems()
            let count = try await controller.indexLibrary()
            // The library is empty until it's synced for the first time.
            guard count > 0 else { return }
            controller.index.beginBatch()
            try await controller.index.endBatch(withClientState: state)
            DDLogInfo("SpotlightIndexController: indexed \(count) objects in \(Date().timeIntervalSince(start))s")
        }
    }

    private func run(_ action: @escaping @MainActor (SpotlightIndexController) async throws -> Void) {
        let previousTask = task
        previousTask?.cancel()
        task = Task { [weak self] in
            await previousTask?.value
            guard let self else { return }
            do {
                try await action(self)
            } catch is CancellationError {
                DDLogInfo("SpotlightIndexController: cancelled")
            } catch let error {
                DDLogError("SpotlightIndexController: can't update index - \(error)")
            }
        }
    }

    /// State is stored in the index, so it's lost together with its content.
    private func lastState() async -> Data? {
        return await withCheckedContinuation { continuation in
            index.fetchLastClientState { state, _ in
                continuation.resume(returning: state)
            }
        }
    }

    private func indexLibrary() async throws -> Int {
        let collections = try await session.read { try ZoteroCollectionQuery.collections(in: $0) }
        try await index.indexAppEntities(collections)
        var count = collections.count
        count += try await index(IndexedContent.itemIdentifiers, entities: IndexedContent.items)
        count += try await index(IndexedContent.noteIdentifiers, entities: IndexedContent.notes)
        count += try await index(IndexedContent.annotationIdentifiers, entities: IndexedContent.annotations)
        return count
    }

    private func index<Entity: IndexedEntity>(
        _ identifiers: @escaping @Sendable (DbCoordinator) throws -> [LibraryObjectIdentifier],
        entities: @escaping @Sendable ([LibraryObjectIdentifier], DbCoordinator) throws -> [Entity]
    ) async throws -> Int {
        let identifiers = try await session.read(identifiers)
        for start in stride(from: 0, to: identifiers.count, by: Self.batchSize) {
            try Task.checkCancellation()
            let batch = Array(identifiers[start..<min(start + Self.batchSize, identifiers.count)])
            try await index.indexAppEntities(try await session.read { try entities(batch, $0) })
        }
        return identifiers.count
    }
}

#endif
