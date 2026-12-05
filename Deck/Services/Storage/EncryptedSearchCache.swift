// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import os
@preconcurrency import SQLite

nonisolated final class EncryptedSearchCache: Sendable {
    private struct Fields: Sendable {
        let text: String
        let app: String
        let title: String

        var byteCount: Int { text.utf8.count + app.utf8.count + title.utf8.count }
    }

    private final class Entry: Sendable {
        let fields: Fields
        let cost: Int

        init(_ fields: Fields, cost: Int) {
            self.fields = fields
            self.cost = cost
        }
    }

    private static let entryLimit = 300
    private static let byteLimit = 4 * 1024 * 1024

    // The NSCache is only accessed while holding the state lock.
    private struct State: @unchecked Sendable {
        var scope: UInt64 = 0
        var revision: UInt64 = 0
        let entries: NSCache<NSNumber, Entry> = {
            let cache = NSCache<NSNumber, Entry>()
            cache.countLimit = entryLimit
            cache.totalCostLimit = byteLimit
            return cache
        }()
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var scope: UInt64 { state.withLock { $0.scope } }

    func revision(in scope: UInt64) -> UInt64? {
        state.withLock { $0.scope == scope ? $0.revision : nil }
    }

    func invalidate(ids: [Int64]? = nil, revokingScope: Bool = false) {
        if ids?.isEmpty == true { return }
        state.withLock {
            $0.revision &+= 1
            if revokingScope { $0.scope &+= 1 }
            if let ids {
                for id in ids { $0.entries.removeObject(forKey: NSNumber(value: id)) }
            } else {
                $0.entries.removeAllObjects()
            }
        }
    }

    @concurrent
    func matchingIDs(
        in rows: [Row], keyword: String, limit: Int, scope: UInt64, revision: UInt64,
        firstRowIndex: Int, loadKey: @Sendable () async -> SymmetricKey?
    ) async -> [Int64]? {
        guard limit > 0 else { return [] }
        var matches: [Int64] = []
        matches.reserveCapacity(min(limit, rows.count))
        var key: SymmetricKey?
        var requestedKey = false
        var cacheBytesLeft = Self.byteLimit

        for (index, row) in rows.enumerated() {
            if matches.count == limit { break }
            guard !Task.isCancelled else { return nil }
            guard let id = try? row.get(Col.id) else { continue }
            let cacheKey = NSNumber(value: id)
            let (currentScope, cached) = state.withLock {
                ($0.scope, $0.revision == revision ? $0.entries.object(forKey: cacheKey) : nil)
            }
            guard currentScope == scope else { return nil }

            let fields: Fields
            if let cached {
                cacheBytesLeft -= cached.cost
                fields = cached.fields
            } else {
                guard let text = try? row.get(Col.searchText), let app = try? row.get(Col.appName) else { continue }
                let title = (try? row.get(Col.customTitle)) ?? ""
                let textData = Self.sealedData(text)
                let appData = Self.sealedData(app)
                let titleData = Self.sealedData(title)
                let needsKey = textData != nil || appData != nil || titleData != nil
                if needsKey, !requestedKey {
                    requestedKey = true
                    key = await loadKey()
                    guard !Task.isCancelled, self.scope == scope else { return nil }
                }

                fields = Fields(
                    text: Self.normalized(text, from: textData, key: key),
                    app: Self.normalized(app, from: appData, key: key),
                    title: Self.normalized(title, from: titleData, key: key)
                )
                // Keep the newest prefix warm across repeated scans. Inserting the
                // tail would evict entries before the next scan can reuse them.
                if firstRowIndex + index < Self.entryLimit, cacheBytesLeft > 0, !needsKey || key != nil {
                    let cost = fields.byteCount
                    if cost <= cacheBytesLeft {
                        state.withLock {
                            guard $0.scope == scope, $0.revision == revision else { return }
                            $0.entries.setObject(Entry(fields, cost: cost), forKey: cacheKey, cost: cost)
                        }
                        cacheBytesLeft -= cost
                    }
                }
            }
            if fields.text.contains(keyword) || fields.app.contains(keyword) || fields.title.contains(keyword) {
                matches.append(id)
            }
        }

        guard !Task.isCancelled, self.scope == scope else { return nil }
        return matches
    }

    private static func sealedData(_ raw: String) -> Data? {
        // A combined AES-GCM box has a 12-byte nonce and a 16-byte tag.
        guard raw.utf8.count >= 38, let data = Data(base64Encoded: raw), data.count >= 28 else { return nil }
        return data
    }

    private static func normalized(_ raw: String, from data: Data?, key: SymmetricKey?) -> String {
        guard let data, let key,
              let plaintext = SecurityService.decryptWithKeySilently(data, using: key),
              let text = String(data: plaintext, encoding: .utf8) else { return raw.lowercased() }
        return text.lowercased()
    }
}
