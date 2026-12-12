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
        let allowCompact = keyword.count >= 3 && !keyword.contains(where: \.isWhitespace)
        let hasAlias = SearchAppAliases.hasAlias(forQuery: keyword)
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
                    text: Self.decoded(text, from: textData, key: key),
                    app: Self.decoded(app, from: appData, key: key),
                    title: Self.decoded(title, from: titleData, key: key)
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
            let appPath = (try? row.get(Col.appPath)) ?? ""
            let bundleName = appPath.isEmpty ? "" : SearchQuery.appBundleName(from: appPath)
            let matchesDirect = SearchQueryMatcher.foldedContains(keyword, in: fields.text)
                || SearchQueryMatcher.foldedContains(keyword, in: fields.app)
                || SearchQueryMatcher.foldedContains(keyword, in: fields.title)
                || (!bundleName.isEmpty && SearchQueryMatcher.foldedContains(keyword, in: bundleName))
            let matchesCompact = allowCompact && (
                (fields.app.contains(where: \.isWhitespace) && SearchQueryMatcher.foldedContains(keyword, in: SearchQuery.removingSpaces(fields.app)))
                || (!bundleName.isEmpty && bundleName.contains(where: \.isWhitespace) && SearchQueryMatcher.foldedContains(keyword, in: SearchQuery.removingSpaces(bundleName)))
            )
            let matchesAlias = hasAlias && SearchAppAliases.matches(query: keyword, appName: fields.app, bundleName: bundleName)
            if matchesDirect || matchesCompact || matchesAlias {
                matches.append(id)
            }
        }

        guard !Task.isCancelled, self.scope == scope else { return nil }
        return matches
    }

    @concurrent
    func matchingFaceted(
        in rows: [Row],
        prepared: SearchQueryMatcher.PreparedQuery,
        appFilter: SearchRuleFilters.AppFilter? = nil,
        limit: Int,
        scope: UInt64,
        revision: UInt64,
        firstRowIndex: Int,
        loadKey: @Sendable () async -> SymmetricKey?
    ) async -> [DeckSQLManager.FacetedMatch]? {
        guard limit > 0 else { return [] }
        var matches: [DeckSQLManager.FacetedMatch] = []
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
                    text: Self.decoded(text, from: textData, key: key),
                    app: Self.decoded(app, from: appData, key: key),
                    title: Self.decoded(title, from: titleData, key: key)
                )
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

            // App names are encrypted at rest. Apply the rule before any result limit.
            let appPath = (try? row.get(Col.appPath)) ?? ""
            if let appFilter, !appFilter.matches(appName: fields.app, appPath: appPath) { continue }

            let timestamp = (try? row.get(Col.ts)) ?? 0
            let candidate = SearchCandidate(
                title: fields.title,
                text: fields.text,
                appName: fields.app,
                appPath: appPath,
                itemType: (try? row.get(Col.itemType)) ?? "",
                pasteboardType: (try? row.get(Col.type)) ?? "",
                tagId: (try? row.get(Col.tagId)) ?? -1,
                receivedFromLAN: (try? row.get(Col.receivedFromLan)) ?? false,
                timestamp: timestamp
            )
            if let score = SearchQueryMatcher.evaluateLiteral(prepared, against: candidate) {
                matches.append(DeckSQLManager.FacetedMatch(id: id, timestamp: timestamp, score: score))
            }
        }

        guard !Task.isCancelled, self.scope == scope else { return nil }
        return matches
    }

    @concurrent
    static func filterByApp(_ rows: [Row], matching filter: SearchRuleFilters.AppFilter) async -> [Row] {
        let key = await SecurityService.loadSearchKey()
        return rows.filter { row in
            guard !Task.isCancelled, let raw = try? row.get(Col.appName) else { return false }
            let name = decoded(raw, from: sealedData(raw), key: key)
            return filter.matches(appName: name, appPath: (try? row.get(Col.appPath)) ?? "")
        }
    }

    private static func sealedData(_ raw: String) -> Data? {
        // A combined AES-GCM box has a 12-byte nonce and a 16-byte tag.
        guard raw.utf8.count >= 38, let data = Data(base64Encoded: raw), data.count >= 28 else { return nil }
        return data
    }

    // Preserve case for word-boundary scoring (e.g. "myAsset"). Matching folds
    // case only when comparing characters, just as on unencrypted rows.
    private static func decoded(_ raw: String, from data: Data?, key: SymmetricKey?) -> String {
        guard let data, let key,
              let plaintext = SecurityService.decryptWithKeySilently(data, using: key),
              let text = String(data: plaintext, encoding: .utf8) else { return raw }
        return text
    }
}
