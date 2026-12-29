//
//  SubmitDeletionSyncAction.swift
//  Zotero
//
//  Created by Michal Rentka on 30/01/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift
import RxSwift

struct SubmitDeletionSyncAction: SyncAction {
    typealias Result = (Int, Bool)

    let keys: [String]
    let object: SyncObject
    let version: Int
    let libraryId: LibraryIdentifier
    let userId: Int
    let webDavEnabled: Bool

    unowned let apiClient: ApiClient
    unowned let dbStorage: DbStorage
    let queue: DispatchQueue
    let scheduler: SchedulerType

    var result: Single<(Int, Bool)> {
        let request = SubmitDeletionsRequest(libraryId: self.libraryId, userId: self.userId, objectType: self.object, keys: self.keys, version: self.version)
        return self.apiClient.send(request: request, queue: self.queue)
                             .observe(on: self.scheduler)
                             .flatMap({ _, response -> Single<Int> in
                                 return Single.just(response.allHeaderFields.lastModifiedVersion)
                             })
                             .flatMap({ version -> Single<(Int, Bool)> in
                                 return self.deleteFromDb(version: version).flatMap({ Single.just((version, $0)) })
                             })
    }

    private func deleteFromDb(version: Int) -> Single<Bool> {
        return Single.create { subscriber -> Disposable in
            do {
                var didCreateDeletions = false

                try self.dbStorage.perform(on: self.queue, with: { coordinator in
                    let updateVersion = UpdateVersionsDbRequest(version: version, libraryId: self.libraryId, type: .object(self.object))
                    var requests: [DbRequest] = [updateVersion]

                    switch self.object {
                    case .collection:
                        requests.insert(DeleteObjectsDbRequest<RCollection>(keys: self.keys, libraryId: self.libraryId), at: 0)

                    case .item, .trash:
                        let otherKeys = Array(
                            try coordinator.perform(request: ReadItemsWithKeysDbRequest(keys: Set(self.keys), libraryId: self.libraryId))
                                .filter(.item(notTypeIn: [ItemTypes.annotation]))
                                .map({ $0.key })
                        )
                        requests.insert(DeleteSubmittedAnnotationsDbRequest(keys: self.keys, libraryId: self.libraryId), at: 0)
                        requests.insert(DeleteObjectsDbRequest<RItem>(keys: otherKeys, libraryId: self.libraryId), at: 0)
                        if self.webDavEnabled {
                            // This one needs to happen before `DeleteObjectsDbRequest`, because it reads item keys and checks whether they are actually attachment items
                            didCreateDeletions = try coordinator.perform(request: CreateWebDavDeletionsDbRequest(keys: self.keys, libraryId: self.libraryId))
                        }

                    case .search:
                        requests.insert(DeleteObjectsDbRequest<RSearch>(keys: self.keys, libraryId: self.libraryId), at: 0)

                    case .settings:
                        // RLastReadDate setting is synced in user library, but it's stored for group libraries, the key is in format "lastRead_g<id>_<key>", so we extract group ids and remove appropriate objects
                        var groupedSettings: [LibraryIdentifier: [String]] = [:]
                        for uid in keys {
                            // only lastRead is deletable
                            guard uid.starts(with: "lastRead_"), let (key, libraryId) = try? SettingKeyParser.parse(key: uid) else { continue }
                            groupedSettings[libraryId, default: []].append(key)
                        }
                        for (libraryId, keys) in groupedSettings {
                            requests.insert(DeleteObjectsDbRequest<RLastReadDate>(keys: keys, libraryId: libraryId), at: 0)
                        }
                    }

                    try coordinator.perform(writeRequests: requests)

                    coordinator.invalidate()
                })

                subscriber(.success(didCreateDeletions))
            } catch let error {
                DDLogError("SubmitDeletionSyncAction: can't delete objects - \(error)")
                subscriber(.failure(error))
            }

            return Disposables.create()
        }
    }
}
