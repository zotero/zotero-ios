//
//  SpotlightIndexManifest.swift
//  Zotero
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

#if FEATURE_GATE_APP_INTENTS || FEATURE_GATE_ALL

import Foundation

/// Describes what is stored in the Spotlight index, so that only differences from the library have to be indexed.
struct SpotlightIndexManifest: Codable, Equatable, Sendable {
    struct Difference: Equatable, Sendable {
        let updated: Set<String>
        let removed: Set<String>
    }

    /// Marks objects which have to be indexed again, or removed if they aren't in the library anymore.
    private static let pending = 0

    /// Stored also in the index as its client state. When they don't match, the index was lost or contains something else.
    let id: UUID
    let version: Int
    let userId: Int
    private var fingerprints: [String: [String: Int]]

    init(version: Int, userId: Int) {
        id = UUID()
        self.version = version
        self.userId = userId
        fingerprints = [:]
    }

    var count: Int {
        return fingerprints.values.reduce(0, { $0 + $1.count })
    }

    func difference(from current: [String: Int], of kind: IndexedContent.Kind) -> Difference {
        let indexed = fingerprints[kind.rawValue] ?? [:]
        return Difference(updated: Set(current.filter({ indexed[$0.key] != $0.value }).keys), removed: Set(indexed.keys.filter({ current[$0] == nil })))
    }

    mutating func setIndexed(_ keys: some Sequence<String>, of kind: IndexedContent.Kind, fingerprints current: [String: Int]) {
        for key in keys {
            fingerprints[kind.rawValue, default: [:]][key] = current[key]
        }
    }

    mutating func setPending(_ keys: some Sequence<String>, of kind: IndexedContent.Kind) {
        for key in keys {
            fingerprints[kind.rawValue, default: [:]][key] = Self.pending
        }
    }

    mutating func setAllPending(of kind: IndexedContent.Kind) {
        fingerprints[kind.rawValue] = fingerprints[kind.rawValue]?.mapValues({ _ in Self.pending })
    }

    mutating func remove(_ keys: some Sequence<String>, of kind: IndexedContent.Kind) {
        for key in keys {
            fingerprints[kind.rawValue]?[key] = nil
        }
    }
}

extension SpotlightIndexManifest {
    static func load(from file: File) -> SpotlightIndexManifest? {
        guard let data = try? Data(contentsOf: file.createUrl()) else { return nil }
        return try? PropertyListDecoder().decode(SpotlightIndexManifest.self, from: data)
    }

    func save(to file: File) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(self)
        try FileManager.default.createMissingDirectories(for: file.createRelativeUrl())
        try data.write(to: file.createUrl(), options: .atomic)
    }
}

#endif
