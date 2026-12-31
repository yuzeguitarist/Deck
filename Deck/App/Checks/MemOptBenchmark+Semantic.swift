// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import CryptoKit
import Foundation
@preconcurrency import SQLite

extension MemOptBenchmark {
    @MainActor
    static func checkSemanticBackfill(manager: DeckSQLManager, dbPath: String) async throws {
        guard dbCounts(dbPath).items == 0 else { throw BenchError("semantic backfill check requires an empty database") }
        let item = ClipboardItem(
            pasteboardType: .string, data: Data(" ".utf8), previewData: nil, timestamp: 1,
            appPath: "", appName: "", searchText: " ", contentLength: 1,
            uniqueId: "semantic-backfill-check", itemType: .text
        )
        let id = await manager.insert(item: item, scheduleSemanticEmbedding: false)
        guard id > 0 else { throw BenchError("could not insert backfill fixture") }
        manager.storeSemanticEmbeddingSkipMarker(id: id, normalizedText: "", reason: "empty")

        func completedCheck() -> WeakWriterConnection? {
            manager.syncOnDBQueue {
                guard let db = manager.db, let check = manager.completedSemanticBackfillCheck?.connection,
                      check.value === db else { return nil }
                return check
            }
        }

        func resume(after previous: WeakWriterConnection) async throws -> WeakWriterConnection {
            manager.resumeDeferredSemanticEmbeddings()
            guard await wait(5, {
                completedCheck().map { $0 !== previous } == true &&
                    manager.semanticEmbeddingBackfillStateQueue.sync { !manager.semanticEmbeddingBackfillInProgress }
            }),
                  let current = completedCheck() else { throw BenchError("semantic backfill did not renew the check") }
            let counts = dbCounts(dbPath)
            guard counts.items == 1, counts.embedded == 1 else { throw BenchError("semantic backfill did not restore the embedding") }
            return current
        }

        let initial = try manager.syncOnDBQueue {
            manager.scheduleSemanticEmbeddingBackfillIfNeeded()
            guard let check = manager.completedSemanticBackfillCheck?.connection else { throw BenchError("no completed semantic backfill check") }
            manager.scheduleSemanticEmbeddingBackfillIfNeeded()
            guard manager.completedSemanticBackfillCheck?.connection === check else {
                throw BenchError("unchanged database repeated the semantic backfill scan")
            }
            return check
        }
        let delete = "DELETE FROM ClipboardHistory_embedding WHERE id = ?"
        try manager.syncOnDBQueue { _ = try manager.db?.run(delete, id) }
        let afterLocal = try await resume(after: initial)
        do {
            let external = try Connection(dbPath)
            external.busyTimeout = 1
            try external.run(delete, id)
        }
        let afterExternal = try await resume(after: afterLocal)
        manager.reinitialize()
        _ = try await resume(after: afterExternal)
        print("MEMOPT_SEMANTIC_BACKFILL_OK")
    }

    @MainActor
    static func checkSemanticProjection(manager: DeckSQLManager) async throws {
        let key = SymmetricKey(size: .bits256)
        func seal(_ bytes: Data) throws -> Data {
            guard let combined = try AES.GCM.seal(bytes, using: key).combined else {
                throw BenchError("missing semantic fixture ciphertext")
            }
            return combined
        }

        let scope = manager.encryptedSearchCache.scope
        let isCurrent: @Sendable () -> Bool = { manager.encryptedSearchCache.scope == scope }
        let loadKey: @Sendable () async -> SymmetricKey? = { pthread_main_np() == 0 ? key : nil }
        let vector: [Float] = [1, 0, 0]
        let encryptedVector = try seal(vector.withUnsafeBufferPointer { Data(buffer: $0) })
        let count = Const.pageSize * 2 + 3
        let expectedText: [Int64: String] = try manager.syncOnDBQueue {
            guard let db = manager.db else { throw BenchError("missing semantic fixture database") }
            let history = Table("ClipboardHistory")
            let embeddings = Table("ClipboardHistory_embedding")
            var expected: [Int64: String] = [:]
            // Publish each candidate and its fixture embedding in the same commit.
            try db.transaction {
                for index in 0..<count {
                    let text = index == 0
                        ? String(repeating: " ", count: ClipboardItem.deferredSearchTextThreshold + 1) + "long semantic text"
                        : "Semantic text \(index)"
                    let bytes = Data(text.utf8)
                    let ciphertext = try seal(bytes).base64EncodedString()
                    let id = try db.run(history.insert(
                        Col.uniqueId <- "semantic-projection-\(index)", Col.type <- PasteboardType.string.rawValue,
                        Col.itemType <- ClipItemType.text.rawValue, Col.data <- Data(), Col.ts <- 1,
                        Col.appPath <- "", Col.appName <- "", Col.searchText <- ciphertext, Col.length <- bytes.count,
                        Col.isEncrypted <- true
                    ))
                    let normalized = SemanticSearchService.normalizedSemanticText(text)
                    expected[id] = normalized
                    let hash = SemanticSearchService.semanticTextHash(normalizedText: normalized)
                    try db.run(embeddings.insert(
                        EmbeddingCol.id <- id, EmbeddingCol.textHash <- hash, EmbeddingCol.embedding <- encryptedVector
                    ))
                }
            }
            return expected
        }

        let rows = await manager.fetchListPage(limit: count)
        let candidates = await manager.prepareSemanticCandidates(
            in: rows, securityMode: true, isCurrent: isCurrent, loadKey: loadKey
        )
        let expectedOrder = expectedText.keys.sorted(by: >)
        guard candidates.map(\.id) == expectedOrder,
              candidates.allSatisfy({ $0.normalizedText == expectedText[$0.id] }) else {
            throw BenchError("semantic projection changed the normalized text or candidate order")
        }
        let hashes = expectedText.mapValues { SemanticSearchService.semanticTextHash(normalizedText: $0) }
        var staleHashes = hashes
        staleHashes[expectedOrder[0]] = "stale"
        let cached = await manager.fetchSemanticEmbeddings(
            expectedHashes: staleHashes, securityMode: true, isCurrent: isCurrent, loadKey: loadKey
        )
        guard cached.keys.sorted(by: >) == Array(expectedOrder.dropFirst()),
              cached.values.allSatisfy({ $0 == vector }) else {
            throw BenchError("semantic embedding loader accepted stale data or failed to decrypt a match")
        }

        let ranked = await SemanticSearchService.shared.rank(
            normalizedQuery: "semantic query", queryVector: vector, candidates: candidates, limit: count,
            loadEmbeddings: { requested in
                await manager.fetchSemanticEmbeddings(
                    expectedHashes: requested, securityMode: true, isCurrent: isCurrent, loadKey: loadKey
                )
            },
            isCurrent: isCurrent,
            storeEmbedding: { _, _, _ in }
        )
        guard ranked == expectedOrder else { throw BenchError("semantic ranking changed tie order") }
        let revoked = await SemanticSearchService.shared.rank(
            normalizedQuery: "semantic query", queryVector: vector, candidates: candidates, limit: count,
            loadEmbeddings: { _ in
                manager.encryptedSearchCache.invalidate(revokingScope: true)
                return cached
            },
            isCurrent: isCurrent,
            storeEmbedding: { _, _, _ in }
        )
        guard revoked.isEmpty else { throw BenchError("revoked semantic search returned matches") }
        print("MEMOPT_SEMANTIC_PROJECTION_OK")
    }

    @MainActor
    static func checkSemanticLexicalRanking(manager: DeckSQLManager) async throws {
        enum Storage { case plain, sealed, corrupt }
        let db = try Connection(.inMemory)
        let key = SymmetricKey(size: .bits256)
        let longText = String(repeating: "x", count: ClipboardItem.deferredSearchTextThreshold + 1) + " Café Needle"
        let corruptBox = String(repeating: "AQID", count: 16)
        let fixtures: [(id: Int64, text: String, app: String, title: String?, storage: Storage)] = [
            (99, "Corrupt envelope: café needle", "", nil, .corrupt),
            (65, " \tCAFE NEEDLE ", "", nil, .plain),
            (90, corruptBox, "", nil, .corrupt),
            (10, "unrelated", "Café Needle Search", nil, .sealed),
            (4, "prefix café needle suffix", "", nil, .sealed),
            (7, "unrelated", "", "Bóost outside cap", .plain),
            (20, "unrelated", "", "  CAFÉ\r\nNEEDLE  ", .sealed),
            (70, longText, "", nil, .sealed),
            (50, "unrelated", "", "Boost Édition Café Needle", .plain)
        ]

        func readRows(_ table: Table) throws -> [Row] {
            try fixtures.map { record in
                guard let row = try db.pluck(table.filter(Col.id == record.id)) else {
                    throw BenchError("missing lexical fixture row \(record.id)")
                }
                return row
            }
        }

        func fixtureRows(_ table: Table, encrypted: Bool) throws -> [Row] {
            try db.run(table.create { columns in
                columns.column(Col.id, primaryKey: true)
                columns.column(Col.uniqueId)
                columns.column(Col.type)
                columns.column(Col.itemType)
                columns.column(Col.data)
                columns.column(Col.previewData)
                columns.column(Col.ts)
                columns.column(Col.appPath)
                columns.column(Col.appName)
                columns.column(Col.customTitle)
                columns.column(Col.searchText)
                columns.column(Col.length)
                columns.column(Col.tagId)
                columns.column(Col.blobPath)
                columns.column(Col.isEncrypted)
            })
            for record in fixtures {
                func encode(_ text: String) throws -> String {
                    guard encrypted, record.storage == .sealed else { return text }
                    guard let combined = try AES.GCM.seal(Data(text.utf8), using: key).combined else {
                        throw BenchError("missing lexical fixture ciphertext")
                    }
                    return combined.base64EncodedString()
                }
                try db.run(table.insert(
                    Col.id <- record.id, Col.uniqueId <- "lexical-\(record.id)", Col.type <- PasteboardType.string.rawValue,
                    Col.itemType <- ClipItemType.text.rawValue, Col.data <- Data(), Col.ts <- 1,
                    Col.appPath <- "", Col.appName <- encode(record.app), Col.customTitle <- record.title.map(encode),
                    Col.searchText <- encode(record.text), Col.length <- record.text.utf8.count, Col.tagId <- -1,
                    Col.isEncrypted <- (encrypted && record.storage != .plain)
                ))
            }
            return try readRows(table)
        }

        let fixture = Table("fixture")
        let originalRows = try fixtureRows(fixture, encrypted: true)
        let originalByID = Dictionary(uniqueKeysWithValues: zip(fixtures.map(\.id), originalRows))
        guard let malformed = try db.pluck(fixture.select(Col.id, Col.ts, Col.searchText).filter(Col.id == 99)) else {
            throw BenchError("could not project malformed lexical row")
        }
        let rows = [malformed] + originalRows
        let plaintext = try fixtureRows(Table("plaintext"), encrypted: false)
        let semanticCandidates = await manager.prepareSemanticCandidates(
            in: [malformed] + plaintext, securityMode: false, isCurrent: { true }, loadKey: { nil }
        )
        guard semanticCandidates.map(\.id) == fixtures.map(\.id) else {
            throw BenchError("a malformed row entered the semantic candidate window")
        }
        let items = await manager.mapRowsToClipboardItems(plaintext, loadFullData: true)
        let query = "caFe neEdLe"
        let expected: [Int64] = [65, 20, 50, 99, 4, 70, 10, 90, 7]
        let semantic = SemanticSearchService.shared
        guard items.map(\.id) == fixtures.map({ Optional($0.id) }),
              items.map(\.searchText) == fixtures.map(\.text),
              items.first(where: { $0.id == 20 })?.displayTitle == "CAFÉ NEEDLE",
              items.map({ semantic.lexicalMatchStrength(query: query, text: $0.searchText, title: $0.displayTitle,
                                                         appName: $0.appName) }) == [2, 4, 0, 1, 2, 0, 4, 2, 3],
              semantic.rerankByLexicalMatch(items, keyword: query, fields: { ($0.searchText, $0.displayTitle, $0.appName) })
                  .compactMap(\.id) == expected else {
            throw BenchError("plaintext lexical oracle did not match the fixture scores")
        }

        func rawTextFields(_ row: Row) throws -> [Data?] {
            let fields: [String?] = [try row.get(Col.searchText), try row.get(Col.appName), try row.get(Col.customTitle)]
            return fields.map { $0.map { Data($0.utf8) } }
        }

        func check(_ ranked: [(id: Int64, row: Row)]?, expected: [Int64]) throws {
            guard let ranked, ranked.map(\.id) == expected else {
                throw BenchError("semantic lexical order was \(ranked?.map(\.id) ?? []), expected \(expected)")
            }
            for (id, row) in ranked {
                guard let original = originalByID[id], try row.get(Col.id) == id,
                      try rawTextFields(row) == rawTextFields(original),
                      try row.get(Col.isEncrypted) == original.get(Col.isEncrypted) else {
                    throw BenchError("semantic lexical ranking changed the returned row \(id)")
                }
            }
        }

        let cache = EncryptedSearchCache()
        let scope = cache.scope
        let isCurrent: @Sendable () -> Bool = { cache.scope == scope }
        let loadKey: @Sendable () async -> SymmetricKey? = { pthread_main_np() == 0 ? key : nil }
        try await check(DeckDataStore.rankHybridRows(
            rows, keyword: query, titleKeyword: nil, limit: expected.count + 1,
            securityMode: true, isCurrent: isCurrent, loadKey: loadKey
        ), expected: expected)
        // The title below the cutoff cannot displace a row inside the cutoff.
        try await check(DeckDataStore.rankHybridRows(
            rows, keyword: query, titleKeyword: "boost", limit: 3,
            securityMode: false, isCurrent: isCurrent, loadKey: loadKey
        ), expected: [50, 65, 20])
        try await check(DeckDataStore.rankHybridRows(
            rows, keyword: query, titleKeyword: query, limit: 3,
            securityMode: true, isCurrent: isCurrent, loadKey: loadKey
        ), expected: [20, 50, 65])
        try await check(DeckDataStore.rankHybridRows(
            rows, keyword: corruptBox, titleKeyword: nil, limit: 1,
            securityMode: true, isCurrent: isCurrent, loadKey: loadKey
        ), expected: [90])

        let updatedText = String(repeating: "x", count: longText.utf8.count)
        guard let updatedCiphertext = try AES.GCM.seal(Data(updatedText.utf8), using: key).combined else {
            throw BenchError("missing updated lexical fixture ciphertext")
        }
        try db.run(fixture.filter(Col.id == 70).update(Col.searchText <- updatedCiphertext.base64EncodedString()))
        try await check(DeckDataStore.rankHybridRows(
            rows, keyword: query, titleKeyword: nil, limit: expected.count + 1,
            securityMode: true, isCurrent: isCurrent, loadKey: loadKey
        ), expected: expected)
        let refreshed = await DeckDataStore.rankHybridRows(
            try readRows(fixture), keyword: query, titleKeyword: nil, limit: expected.count,
            securityMode: true, isCurrent: isCurrent, loadKey: loadKey
        )
        guard refreshed?.map(\.id) == [65, 20, 50, 99, 4, 10, 90, 7, 70] else {
            throw BenchError("semantic lexical ranking did not distinguish old and fresh reads")
        }

        let unavailable = await DeckDataStore.rankHybridRows(
            rows, keyword: query, titleKeyword: nil, limit: 3, securityMode: true, isCurrent: isCurrent, loadKey: { nil }
        )
        let revoked = await DeckDataStore.rankHybridRows(
            rows, keyword: query, titleKeyword: nil, limit: 3, securityMode: true, isCurrent: isCurrent
        ) {
            cache.invalidate(revokingScope: true)
            return key
        }
        guard unavailable == nil, revoked == nil, !isCurrent() else {
            throw BenchError("semantic lexical ranking survived unavailable or revoked key access")
        }
        print("MEMOPT_SEMANTIC_LEXICAL_OK")
    }

    static func waitForEmbeddings(dbPath: String, timeout: TimeInterval) async -> Bool {
        let manager = DeckSQLManager.shared
        let deadline = ContinuousClock.now + .seconds(timeout)
        while true {
            let counts = dbCounts(dbPath)
            // Embeddings and their vector index commit in separate transactions.
            if counts.items > 0, counts.embedded == counts.items,
               manager.semanticEmbeddingBackfillStateQueue.sync(execute: { !manager.semanticEmbeddingBackfillInProgress }),
               manager.vecBackfillStateQueue.sync(execute: { !manager.vecBackfillInProgress }) {
                return true
            }
            guard ContinuousClock.now < deadline else { return false }
            print("MEMOPT_PROGRESS embeddings missing=\(counts.items - counts.embedded) items=\(counts.items)")
            try? await Task.sleep(for: .milliseconds(400))
        }
    }
}
#endif
