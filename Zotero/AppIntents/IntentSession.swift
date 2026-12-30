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

/// Gives app intents access to user data. The system may launch the app in background just to run an intent, before the user session is initialized.
@MainActor
final class IntentSession {
    enum Error: Swift.Error, Equatable, CustomLocalizedStringResourceConvertible {
        case loggedOut
        case deviceLocked

        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .loggedOut:
                return "app_intents.error.logged_out"

            case .deviceLocked:
                return "app_intents.error.device_locked"
            }
        }
    }

    private unowned let controllers: Controllers
    private nonisolated let queue: DispatchQueue

    init(controllers: Controllers) {
        self.controllers = controllers
        queue = DispatchQueue(label: "org.zotero.IntentSession", qos: .userInitiated)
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

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL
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
