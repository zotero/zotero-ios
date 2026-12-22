//
//  RealmDbController.swift
//  Zotero
//
//  Created by Michal Rentka on 04/02/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation
import UIKit

import CocoaLumberjackSwift
import RealmSwift

enum RealmDbError: Error {
    case autocreateMissingPrimaryKey
}

final class RealmDbStorage {
    fileprivate let config: Realm.Configuration
    private let didOpenLock = NSLock()
    private var didOpen = false

    init(config: Realm.Configuration) {
        self.config = config
    }

    var willPerformBetaWipe: Bool {
        return self.config.deleteRealmIfMigrationNeeded
    }

    func clear() {
        guard let realmUrl = self.config.fileURL else { return }
        FileManager.default.clearDatabaseFiles(at: realmUrl)
    }

    fileprivate func performInAutoreleasepoolIfNeeded<Result>(invoking body: () throws -> Result) rethrows -> Result {
        if Thread.isMainThread {
            return try body()
        }
        return try autoreleasepool {
            return try body()
        }
    }

    // Only the first open in a run can migrate, so only it needs a background task.
    fileprivate func createCoordinator(on queue: DispatchQueue) throws -> RealmDbCoordinator {
        let isFirstOpen = didOpenLock.withLock { !didOpen }
        let coordinator = try RealmDbCoordinator(configuration: config, queue: queue, isFirstOpen: isFirstOpen)
        if isFirstOpen {
            didOpenLock.withLock { didOpen = true }
        }
        return coordinator
    }
}

extension RealmDbStorage: DbStorage {
    func perform(on queue: DispatchQueue, with coordinatorAction: (DbCoordinator) throws -> Void) throws {
        try self.performInAutoreleasepoolIfNeeded {
            let coordinator = try createCoordinator(on: queue)
            try coordinatorAction(coordinator)
        }
    }

    func perform(on queue: DispatchQueue, refreshRealm: Bool, invalidateRealm: Bool, with coordinatorAction: (DbCoordinator) throws -> Void) throws {
        try self.performInAutoreleasepoolIfNeeded {
            let coordinator = try createCoordinator(on: queue)
            if refreshRealm {
                coordinator.refresh()
            }
            try coordinatorAction(coordinator)
            if invalidateRealm {
                coordinator.invalidate()
            }
        }
    }

    func perform<Request>(request: Request, on queue: DispatchQueue) throws -> Request.Response where Request: DbResponseRequest {
        return try self.perform(request: request, on: queue, invalidateRealm: false, refreshRealm: false)
    }

    func perform<Request>(request: Request, on queue: DispatchQueue, refreshRealm: Bool) throws -> Request.Response where Request: DbResponseRequest {
        return try self.perform(request: request, on: queue, invalidateRealm: false, refreshRealm: refreshRealm)
    }

    func perform<Request>(request: Request, on queue: DispatchQueue, invalidateRealm: Bool) throws -> Request.Response where Request: DbResponseRequest {
        return try self.perform(request: request, on: queue, invalidateRealm: invalidateRealm, refreshRealm: false)
    }

    func perform<Request>(request: Request, on queue: DispatchQueue, invalidateRealm: Bool, refreshRealm: Bool) throws -> Request.Response where Request: DbResponseRequest {
        return try self.performInAutoreleasepoolIfNeeded {
            let coordinator = try createCoordinator(on: queue)
            if refreshRealm {
                coordinator.refresh()
            }
            let result = try coordinator.perform(request: request)

            if invalidateRealm {
                coordinator.invalidate()
            }

            return result
        }
    }

    func perform(request: DbRequest, on queue: DispatchQueue) throws {
        try self.performInAutoreleasepoolIfNeeded {
            let coordinator = try createCoordinator(on: queue)
            try coordinator.perform(request: request)
            // Since there is no result we can always invalidate realm to free memory
            coordinator.invalidate()
        }
    }

    func perform(writeRequests requests: [DbRequest], on queue: DispatchQueue) throws {
        try self.performInAutoreleasepoolIfNeeded {
            let coordinator = try createCoordinator(on: queue)
            try coordinator.perform(writeRequests: requests)
            // Since there is no result we can always invalidate realm to free memory
            coordinator.invalidate()
        }
    }
}

struct RealmDbCoordinator {
    private let realm: Realm

    init(configuration: Realm.Configuration, queue: DispatchQueue, isFirstOpen: Bool) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        if isFirstOpen {
            realm = try Self.inBackgroundTask {
                try Realm(configuration: configuration, queue: queue)
            }
        } else {
            realm = try Realm(configuration: configuration, queue: queue)
        }
    }
}

extension RealmDbCoordinator {
    private static func inBackgroundTask<Result>(_ block: () throws -> Result) rethrows -> Result {
        #if MAINAPP
        // iOS kills the app (0xdead10cc) if it's suspended while holding the Realm write lock in the app group container.
        let taskId = UIApplication.shared.beginBackgroundTask(withName: "org.zotero.RealmDbCoordinator") {
            DDLogError("RealmDbCoordinator: background time expired")
        }
        defer {
            if taskId != .invalid {
                UIApplication.shared.endBackgroundTask(taskId)
            }
        }
        #endif
        return try block()
    }

    private func write<Result>(_ block: () throws -> Result) throws -> Result {
        return try Self.inBackgroundTask {
            try realm.write(block)
        }
    }
}

extension RealmDbCoordinator: DbCoordinator {
    func perform(request: DbRequest) throws {
        if !request.needsWrite {
            try request.process(in: self.realm)
            return
        }

        if self.realm.isInWriteTransaction {
            DDLogError("RealmDbCoordinator: realm already writing \(type(of: request))")
            try request.process(in: self.realm)
            return
        }

        try write {
            try request.process(in: self.realm)
        }
    }

    func perform<Request>(request: Request) throws -> Request.Response where Request: DbResponseRequest {
        if !request.needsWrite {
            return try request.process(in: self.realm)
        }

        if self.realm.isInWriteTransaction {
            DDLogError("RealmDbCoordinator: realm already writing \(type(of: request))")
            return try request.process(in: self.realm)
        }

        return try write {
            return try request.process(in: self.realm)
        }
    }

    func perform(writeRequests requests: [DbRequest]) throws {
        if Thread.isMainThread {
            DDLogWarn("!!! RealmDbStorage: writing on main thread")
        }

        if self.realm.isInWriteTransaction {
            DDLogError("RealmDbCoordinator: realm already writing")
            for request in requests {
                guard request.needsWrite else { continue }
                DDLogError("\(type(of: request))")
                try request.process(in: self.realm)
            }
            return
        }

        try write {
            for request in requests {
                guard request.needsWrite else { continue }
                try request.process(in: self.realm)
            }
        }
    }

    fileprivate func refresh() {
        self.realm.refresh()
    }

    func invalidate() {
        guard !Thread.isMainThread else { return }
        self.realm.invalidate()
    }
}

extension Results where Element: Syncable & Object {
    func uniqueObject(key: String, libraryId: LibraryIdentifier) -> Element? {
        let filtered = filter(.key(key, in: libraryId))

        if filtered.isEmpty {
            return nil
        }

        if filtered.count == 1 {
            return filtered.first
        }

        DDLogError("\(type(of: Element.self)) \(key); \(libraryId) contains more than 1 instance!")

        let sorted = filtered.sorted(byKeyPath: "version", ascending: false)

        if let database = realm, database.isInWriteTransaction {
            for idx in (1..<sorted.count).reversed() {
                database.delete(sorted[idx])
            }
        }

        return sorted.first
    }
}

extension Realm {
    func selfAndSubcollectionKeys(for key: String, libraryId: LibraryIdentifier) -> Set<String> {
        var keys: Set<String> = [key]
        let children = objects(RCollection.self).filter(.parentKey(key, in: libraryId))
        for child in children {
            keys.formUnion(selfAndSubcollectionKeys(for: child.key, libraryId: libraryId))
        }
        return keys
    }
}
