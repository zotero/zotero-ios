//
//  IntentSession.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Combine
import Foundation
import UIKit

import CocoaLumberjackSwift
import RealmSwift

/// Gives app intents access to user data. The system may launch the app in background just to run an intent, before the user session is initialized.
@MainActor
final class IntentSession {
    enum Error: Swift.Error, Equatable, CustomLocalizedStringResourceConvertible {
        case loggedOut
        case deviceLocked
        case notFound

        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .loggedOut:
                return "app_intents.error.logged_out"

            case .deviceLocked:
                return "app_intents.error.device_locked"

            case .notFound:
                return "app_intents.error.not_found"
            }
        }
    }

    private unowned let controllers: Controllers
    private nonisolated let queue: DispatchQueue
    private var sessionCancellable: AnyCancellable?
    private var collectionsToken: NotificationToken?
    private var spotlightSettingCancellable: AnyCancellable?
    /// Stored properties can't be limited to iOS 18, which is required by `SpotlightIndexController`.
    private var _spotlightIndexController: AnyObject?

    init(controllers: Controllers) {
        self.controllers = controllers
        queue = DispatchQueue(label: "org.zotero.IntentSession", qos: .userInitiated)
#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL
        sessionCancellable = controllers.userInitialized.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.observeCollections()
        }
        if #available(iOS 17.2, *) {
            spotlightSettingCancellable = NotificationCenter.default.publisher(for: .spotlightIndexEnabledChanged).sink { _ in
                ZoteroAppShortcuts.updateAppShortcutParameters()
            }
        }
        if #available(iOS 18.0, *) {
            _spotlightIndexController = SpotlightIndexController(controllers: controllers, session: self)
        }
#endif
    }

    /// Intents can run on a locked device, where user data must stay private.
    func userControllers() async throws -> UserControllers {
        guard UIApplication.shared.isProtectedDataAvailable else { throw Error.deviceLocked }
        if controllers.userControllers == nil && !controllers.didInitialize && !controllers.isWaitingForDeviceUnlock {
            await waitForInitialization()
        }
        if let userControllers = controllers.userControllers {
            return userControllers
        }
        throw controllers.isWaitingForDeviceUnlock ? Error.deviceLocked : Error.loggedOut
    }

    /// Realm objects are confined to the queue on which `action` runs, so it has to return detached values.
    nonisolated func read<Value: Sendable>(_ action: @escaping @Sendable (DbCoordinator) throws -> Value) async throws -> Value {
        nonisolated(unsafe) let dbStorage = try await userControllers().dbStorage
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [queue] in
                do {
                    var value: Value?
                    try dbStorage.perform(on: queue, refreshRealm: true, invalidateRealm: true) { coordinator in
                        value = try action(coordinator)
                    }
                    guard let value else { throw DbError.objectNotFound }
                    continuation.resume(returning: value)
                } catch let error {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// The intent may run before the app has a window in foreground. The screen is then shown when there is one.
    func show(_ kind: (CustomURLController) -> CustomURLController.Kind?) async throws {
        let urlController = try await userControllers().customUrlController
        guard let kind = kind(urlController) else { throw Error.notFound }
        let scenes = UIApplication.shared.connectedScenes.sorted(by: { $0.activationState == .foregroundActive && $1.activationState != .foregroundActive })
        let isShown = scenes.contains(where: { scene in
            guard scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else { return false }
            return (scene.delegate as? SceneDelegate)?.showScreen(for: kind) ?? false
        })
        urlController.pendingKind = isShown ? nil : kind
    }

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL
    @available(iOS 18.0, *)
    var spotlightIndexController: SpotlightIndexController? {
        return _spotlightIndexController as? SpotlightIndexController
    }

    /// The system stores names of collections for phrases of App Shortcuts and has to be told when they change.
    private func observeCollections() {
        collectionsToken = nil
        guard #available(iOS 17.2, *) else { return }
        guard let dbStorage = controllers.userControllers?.dbStorage else {
            ZoteroAppShortcuts.updateAppShortcutParameters()
            return
        }
        do {
            let collections = try dbStorage.perform(request: ReadCollectionsDbRequest(libraryId: .custom(.myLibrary)), on: .main)
            collectionsToken = collections.observe(keyPaths: ["name", "parentKey"]) { _ in
                guard UIApplication.shared.applicationState != .background else { return }
                ZoteroAppShortcuts.updateAppShortcutParameters()
            }
        } catch let error {
            DDLogError("IntentSession: can't observe collections - \(error)")
        }
    }

    func itemTypes() -> [ZoteroItemTypeEntity] {
        let schemaController = controllers.schemaController
        return schemaController.itemTypes.compactMap({ type in
            guard type != ItemTypes.annotation, let name = schemaController.localized(itemType: type) else { return nil }
            return ZoteroItemTypeEntity(id: type, name: name)
        })
        .sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }
#endif

    private func waitForInitialization() async {
        let didInitialize = controllers.userInitialized.map({ _ in })
        let isWaitingForDeviceUnlock = controllers.$isWaitingForDeviceUnlock.filter({ $0 }).map({ _ in })
        var cancellable: AnyCancellable?
        await withCheckedContinuation { continuation in
            cancellable = didInitialize.merge(with: isWaitingForDeviceUnlock).first().sink { continuation.resume() }
        }
        cancellable?.cancel()
    }
}
