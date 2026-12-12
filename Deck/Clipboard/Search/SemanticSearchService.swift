// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

//  On-device semantic search using NLEmbedding

import Foundation
import NaturalLanguage
import Accelerate
import CryptoKit
import os.lock

final class SemanticSearchService: @unchecked Sendable {
    nonisolated static let shared = SemanticSearchService()
    nonisolated static let embeddingModelVersion = "nl-embedding-v3-cjk-word-space"

    private nonisolated enum EmbeddingStrategy: String {
        case englishSentence = "sentence-en"
        case chineseWordMean = "word-mean-zh-Hans"
    }

    private nonisolated final class EmbeddingBox: NSObject, @unchecked Sendable {
        let vector: [Float]; let norm: Float; let inferredModelGeneration: UInt64?
        init(vector: [Float], norm: Float, inferredModelGeneration: UInt64? = nil) {
            self.vector = vector; self.norm = norm; self.inferredModelGeneration = inferredModelGeneration
        }
    }
    nonisolated struct RankCandidate: Sendable { let id: Int64; let timestamp: Int64; let normalizedText: String }
    private nonisolated final class CacheBox: @unchecked Sendable {
        let cache: NSCache<NSString, EmbeddingBox>
        init() { let c = NSCache<NSString, EmbeddingBox>(); c.countLimit = 400; self.cache = c }
    }
    private nonisolated let cacheBox = CacheBox()
    private nonisolated let minQueryLength = 2, minScore = 0.08, minScoreMediumQuery = 0.12, minScoreShortQuery = 0.18
    private nonisolated let shortQueryLength = 2, mediumQueryLength = 4, matrixBlockSize = 256, maxWordEmbeddingTokens = 32
    private nonisolated(unsafe) var englishEmbedding: NLEmbedding?, chineseEmbedding: NLEmbedding?, chineseWordEmbedding: NLEmbedding?
    private nonisolated let embeddingLock = NSRecursiveLock()
    private nonisolated(unsafe) var modelGeneration: UInt64 = 0 // Protected by embeddingLock.
    private nonisolated(unsafe) var loggedEmbeddingKeys = Set<String>()
    private nonisolated(unsafe) var embeddingReleaseWorkItem: DispatchWorkItem?
    private nonisolated(unsafe) var embeddingReleaseGeneration: UInt64 = 0
    private nonisolated let embeddingReleaseLock = NSLock()
    private nonisolated let embeddingReleaseDelay: TimeInterval = 30.0
    private nonisolated init() {}

    nonisolated static func floatVector(from doubles: [Double]) -> [Float] {
        guard !doubles.isEmpty else { return [] }
        var floats = [Float](repeating: 0, count: doubles.count)
        vDSP_vdpsp(doubles, 1, &floats, 1, vDSP_Length(doubles.count))
        return floats
    }

    private nonisolated static let posixLocale = Locale(identifier: "en_US_POSIX")
    private nonisolated static let semanticHashPrefix = Data("\(embeddingModelVersion):".utf8)
    private nonisolated static let baseSemanticHasher: SHA256 = {
        var hasher = SHA256()
        hasher.update(data: semanticHashPrefix)
        return hasher
    }()

    nonisolated static func normalizedSemanticText(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let fast: String? = text.utf8.withContiguousStorageIfAvailable { bytes -> String? in
            guard let base = bytes.baseAddress else { return "" }
            let count = bytes.count
            guard isPureASCIINEON(base, count: count) else { return nil }
            var s = 0, e = count
            while s < e && isASCIIWhitespace(base[s]) { s &+= 1 }
            while e > s && isASCIIWhitespace(base[e &- 1]) { e &-= 1 }
            let len = e &- s
            if len == 0 { return "" }
            let capped = min(len, Const.maxSemanticTextLength)
            if s == 0 && capped == count { return text }
            return String(decoding: UnsafeBufferPointer(start: base + s, count: capped), as: UTF8.self)
        } ?? nil
        if let fast { return fast }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let end = trimmed.index(trimmed.startIndex, offsetBy: Const.maxSemanticTextLength, limitedBy: trimmed.endIndex),
           end != trimmed.endIndex { return String(trimmed[..<end]) }
        return trimmed
    }

    nonisolated static func semanticTextHash(_ text: String) -> String { semanticTextHash(normalizedText: normalizedSemanticText(text)) }

    nonisolated static func semanticTextHash(normalizedText: String) -> String {
        var hasher = baseSemanticHasher
        let hashed = normalizedText.utf8.withContiguousStorageIfAvailable { buf -> Bool in
            hasher.update(bufferPointer: UnsafeRawBufferPointer(buf)); return true
        } ?? false
        if !hashed { var copy = normalizedText; copy.withUTF8 { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) } }
        return SHA256HexDigits.encode(hasher.finalize())
    }

    @concurrent
    nonisolated func rank(
        normalizedQuery: String, queryVector: [Float], candidates: [RankCandidate], limit: Int,
        loadEmbeddings: @Sendable ([Int64: String]) async -> [Int64: [Float]],
        isCurrent: @Sendable () -> Bool, storeEmbedding: @Sendable (Int64, String, [Float]) -> Void
    ) async -> [Int64] {
        func canContinue() -> Bool { !Task.isCancelled && isCurrent() }
        guard canContinue(), normalizedQuery.count >= minQueryLength else { return [] }
        let queryNorm = vectorNorm(queryVector)
        guard queryNorm > 0 else { return [] }
        cancelEmbeddingRelease(); defer { scheduleEmbeddingRelease() }
        let queryStrategy = embeddingStrategy(for: normalizedQuery), scoreThreshold = minimumScore(for: normalizedQuery)
        var prepared: [(candidate: RankCandidate, textHash: String)] = []; prepared.reserveCapacity(candidates.count)
        var expectedHashes: [Int64: String] = [:]; expectedHashes.reserveCapacity(candidates.count)
        for candidate in candidates {
            guard canContinue() else { return [] }
            guard !candidate.normalizedText.isEmpty, embeddingStrategy(for: candidate.normalizedText) == queryStrategy else { continue }
            let textHash = Self.semanticTextHash(normalizedText: candidate.normalizedText)
            prepared.append((candidate, textHash)); expectedHashes[candidate.id] = textHash
        }
        guard !prepared.isEmpty, canContinue() else { return [] }
        let precomputedEmbeddings = await loadEmbeddings(expectedHashes)
        guard canContinue() else { return [] }

        typealias RankedRow = (id: Int64, timestamp: Int64)
        var scored: [(row: RankedRow, score: Double)] = []; scored.reserveCapacity(min(prepared.count, limit))
        let dim = queryVector.count, invQueryNorm = 1.0 / Double(queryNorm)

        var blockMatrix: [Float] = [], blockNorms: [Float] = [], blockRows: [RankedRow] = []
        var dotBuffer: [Float] = []

        func flushBlock() {
            let rowCount = blockRows.count
            guard rowCount > 0 else { return }
            sgemvRowMajor(matrix: blockMatrix, rows: rowCount, cols: dim, vector: queryVector, result: &dotBuffer)
            for i in 0..<rowCount {
                let candNorm = blockNorms[i]
                guard candNorm > 0 else { continue }
                let score = Double(dotBuffer[i]) * invQueryNorm / Double(candNorm)
                if score >= scoreThreshold { scored.append((blockRows[i], score)) }
            }
            blockMatrix.removeAll(keepingCapacity: true)
            blockNorms.removeAll(keepingCapacity: true)
            blockRows.removeAll(keepingCapacity: true)
        }

        for (candidate, textHash) in prepared {
            guard canContinue() else { return [] }
            if let precomputed = precomputedEmbeddings[candidate.id] {
                guard precomputed.count == dim else { continue }
                // Score precomputed embeddings directly in one fused pass without
                // building NSCache keys, locking NSCache, or copying into blockMatrix.
                let (dot, sumSq) = Self.fusedDotAndNormSquared(precomputed, queryVector, count: dim)
                let candNorm = sqrt(sumSq)
                guard candNorm > 0 else { continue }
                let score = Double(dot) * invQueryNorm / Double(candNorm)
                if score >= scoreThreshold { scored.append(((candidate.id, candidate.timestamp), score)) }
                continue
            }
            let box = embeddingBox(for: candidate.normalizedText, cacheKey: "i:\(candidate.id)-\(textHash)")
            guard canContinue() else { return [] }
            if let vector = box?.vector { storeEmbedding(candidate.id, textHash, vector) }
            guard let box, box.vector.count == dim, box.norm > 0 else { continue }
            if blockMatrix.isEmpty {
                blockMatrix.reserveCapacity(matrixBlockSize * dim)
                blockNorms.reserveCapacity(matrixBlockSize)
                blockRows.reserveCapacity(matrixBlockSize)
                if dotBuffer.count < matrixBlockSize { dotBuffer = [Float](repeating: 0, count: matrixBlockSize) }
            }
            blockRows.append((candidate.id, candidate.timestamp))
            blockNorms.append(box.norm)
            blockMatrix.append(contentsOf: box.vector)
            if blockRows.count >= matrixBlockSize { flushBlock() }
        }

        guard canContinue() else { return [] }
        flushBlock()
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.row.timestamp != rhs.row.timestamp { return lhs.row.timestamp > rhs.row.timestamp }
            return lhs.row.id > rhs.row.id
        }
        guard canContinue() else { return [] }
        return scored.prefix(limit).map(\.row.id)
    }

    @concurrent
    nonisolated func queryVector(for normalizedQuery: String) async -> [Float]? {
        guard !Task.isCancelled, normalizedQuery.count >= minQueryLength else { return nil }
        if defersItemEmbedding {
            // A search from outside the panel (CLI, AI tools) also embeds deferred items.
            DeckSQLManager.shared.resumeDeferredSemanticEmbeddings()
        }
        return vector(for: normalizedQuery, cacheKey: "q:\(normalizedQuery)")
    }

    nonisolated func vector(for text: String, cacheKey: String) -> [Float]? {
        cancelEmbeddingRelease()
        let vector = embeddingBox(for: text, cacheKey: cacheKey)?.vector
        scheduleEmbeddingRelease()
        return vector
    }

    nonisolated func vectorCandidateLimit(for resultLimit: Int, query: String) -> Int {
        let normalized = Self.normalizedSemanticText(query)
        let floor = 200
        let cap = normalized.count <= mediumQueryLength ? 600 : 900
        return min(max(resultLimit, floor), cap)
    }

    nonisolated func rerankByLexicalMatch<Item>(
        _ items: [Item], keyword: String, fields: (Item) -> (text: String, title: String?, appName: String)
    ) -> [Item] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, items.count > 1 else { return items }

        let queryKey = lexicalMatchKey(for: trimmed)
        guard !queryKey.isEmpty else { return items }

        let ranked = items.enumerated().map { offset, item in
            let c = fields(item)
            return (
                offset: offset,
                strength: lexicalMatchStrength(queryKey: queryKey, rawQuery: trimmed, text: c.text, title: c.title, appName: c.appName),
                item: item
            )
        }
        guard ranked.contains(where: { $0.strength > 0 }) else { return items }
        return ranked.sorted { $0.strength != $1.strength ? $0.strength > $1.strength : $0.offset < $1.offset }.map(\.item)
    }

    nonisolated func lexicalMatchStrength(query: String, text: String, title: String?, appName: String) -> Int {
        let rawQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return lexicalMatchStrength(queryKey: lexicalMatchKey(for: rawQuery), rawQuery: rawQuery, text: text, title: title, appName: appName)
    }

    nonisolated func lexicalMatchKey(for query: String) -> String { Self.lexicalKey(query) }

    nonisolated func lexicalMatchStrength(queryKey: String, rawQuery: String, text: String, title: String?, appName: String) -> Int {
        guard !queryKey.isEmpty else { return 0 }
        if let fast = Self.lexicalMatchStrengthFast(queryKey: queryKey, rawQuery: rawQuery, text: text, title: title ?? "", appName: appName) {
            return fast
        }
        let titleKey = Self.lexicalKey(title ?? "")
        if titleKey == queryKey || Self.lexicalEquals(text, queryKey: queryKey) { return 4 }
        if titleKey.contains(queryKey) { return 3 }
        if Self.lexicalContains(text, queryKey: queryKey, rawQuery: rawQuery) { return 2 }
        return Self.lexicalKey(appName).contains(queryKey) ? 1 : 0
    }

    nonisolated func clearCache() { cacheBox.cache.removeAllObjects() }

    private nonisolated let panelActiveState = OSAllocatedUnfairLock(initialState: false)

    /// While the panel is closed nobody can search, so new items are embedded later
    /// in one batch instead of loading the language model for every copy.
    nonisolated var defersItemEmbedding: Bool { !panelActiveState.withLock { $0 } }

    nonisolated func setPanelActive(_ active: Bool) {
        let becameActive = panelActiveState.withLock { state -> Bool in
            defer { state = active }
            return active && !state
        }
        if becameActive { DeckSQLManager.shared.resumeDeferredSemanticEmbeddings() }
    }

    private nonisolated func embeddingBox(for text: String, cacheKey: String) -> EmbeddingBox? {
        let clipped = Self.normalizedSemanticText(text)
        guard !clipped.isEmpty else { return nil }
        let key = cacheKey as NSString
        if let cached = cacheBox.cache.object(forKey: key) { return cached }
        let strategy = embeddingStrategy(for: clipped)
        return embeddingLock.withLock {
            if let cached = cacheBox.cache.object(forKey: key), cached.inferredModelGeneration == modelGeneration { return cached }
            guard let floatVector = vectorForTextLocked(clipped, strategy: strategy) else { return nil }
            // Let a waiting miss retry model selection after a fallback or unload.
            let usedPreferredModel = (strategy == .englishSentence) ? (englishEmbedding != nil) : (chineseWordEmbedding != nil)
            let box = EmbeddingBox(vector: floatVector, norm: vectorNorm(floatVector), inferredModelGeneration: usedPreferredModel ? modelGeneration : nil)
            cacheBox.cache.setObject(box, forKey: key)
            return box
        }
    }

    private nonisolated func vectorForTextLocked(_ text: String, strategy: EmbeddingStrategy) -> [Float]? {
        switch strategy {
        case .chineseWordMean:
            if let wordEmbedding = loadEmbeddingLocked(.simplifiedChinese, kind: "word") {
                return chineseWordVector(for: text, embedding: wordEmbedding)
            }
            return loadEmbeddingLocked(.simplifiedChinese, kind: "sentence")?.vector(for: text).map(Self.floatVector(from:))
        case .englishSentence:
            return (loadEmbeddingLocked(.english, kind: "sentence") ?? loadEmbeddingLocked(.simplifiedChinese, kind: "sentence"))?
                .vector(for: text).map(Self.floatVector(from:))
        }
    }

    private nonisolated func embeddingStrategy(for text: String) -> EmbeddingStrategy {
        // Keep all CJK vectors in one embedding space so cosine scores remain valid.
        containsChinese(text) ? .chineseWordMean : .englishSentence
    }

    private nonisolated func containsChinese(_ text: String) -> Bool {
        let fast: Bool? = text.utf8.withContiguousStorageIfAvailable { bytes -> Bool in
            guard let base = bytes.baseAddress else { return false }
            let count = bytes.count
            if Self.isPureASCIINEON(base, count: count) { return false }
            var i = 0
            while i < count {
                let b0 = base[i]
                if b0 < 0x80 { i &+= 1; continue }
                if b0 >= 0xE3 && b0 <= 0xE9 && i &+ 2 < count {
                    let b1 = base[i &+ 1], b2 = base[i &+ 2]
                    if (b2 & 0xC0) == 0x80 {
                        if b0 == 0xE3 { if b1 >= 0x90 && b1 <= 0xBF { return true } }
                        else if b0 == 0xE4 { if (b1 >= 0x80 && b1 <= 0xB6) || (b1 >= 0xB8 && b1 <= 0xBF) { return true } }
                        else if (b1 & 0xC0) == 0x80 { return true }
                    }
                    i &+= 3
                } else { i &+= 1 }
            }
            return false
        }
        return fast ?? text.contains { $0.isChineseCharacter }
    }

    private nonisolated func loadEmbeddingLocked(_ language: NLLanguage, kind: String) -> NLEmbedding? {
        let logKey = "\(kind):\(language.rawValue)"
        defer {
            if !loggedEmbeddingKeys.contains(logKey) {
                if embeddingLoaded(language: language, kind: kind) { log.info("NLEmbedding loaded for \(logKey)") }
                else { log.warn("NLEmbedding unavailable for \(logKey); semantic search will fall back") }
                loggedEmbeddingKeys.insert(logKey)
            }
        }
        switch (language, kind) {
        case (.english, "sentence"):
            if englishEmbedding == nil { englishEmbedding = NLEmbedding.sentenceEmbedding(for: .english) }
            return englishEmbedding
        case (.simplifiedChinese, "sentence"):
            if chineseEmbedding == nil { chineseEmbedding = NLEmbedding.sentenceEmbedding(for: .simplifiedChinese) }
            return chineseEmbedding
        case (.simplifiedChinese, "word"):
            if chineseWordEmbedding == nil { chineseWordEmbedding = NLEmbedding.wordEmbedding(for: .simplifiedChinese) }
            return chineseWordEmbedding
        default: return nil
        }
    }

    private nonisolated func embeddingLoaded(language: NLLanguage, kind: String) -> Bool {
        switch (language, kind) {
        case (.english, "sentence"): return englishEmbedding != nil
        case (.simplifiedChinese, "sentence"): return chineseEmbedding != nil
        case (.simplifiedChinese, "word"): return chineseWordEmbedding != nil
        default: return false
        }
    }

    private nonisolated func chineseWordVector(for text: String, embedding: NLEmbedding) -> [Float]? {
        if let vector = embedding.vector(for: text) { return Self.floatVector(from: vector) }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var sum: [Float] = [], floats: [Float] = [], tokenCount = 0
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            guard tokenCount < maxWordEmbeddingTokens else { return false }
            let token = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, token.contains(where: { $0.isChineseCharacter }),
                  let vector = embedding.vector(for: token) else { return true }
            if sum.isEmpty { sum = Array(repeating: 0, count: vector.count); floats = Array(repeating: 0, count: vector.count) }
            guard sum.count == vector.count else { return true }
            vDSP_vdpsp(vector, 1, &floats, 1, vDSP_Length(vector.count))
            sum.withUnsafeMutableBufferPointer { buf in
                if let p = buf.baseAddress { vDSP_vadd(p, 1, floats, 1, p, 1, vDSP_Length(buf.count)) }
            }
            tokenCount += 1
            return true
        }
        guard tokenCount > 0, !sum.isEmpty else { return nil }
        var divisor = Float(tokenCount)
        sum.withUnsafeMutableBufferPointer { buf in
            if let p = buf.baseAddress { vDSP_vsdiv(p, 1, &divisor, p, 1, vDSP_Length(buf.count)) }
        }
        return sum
    }

    private nonisolated func minimumScore(for query: String) -> Double {
        let count = query.count
        if count <= shortQueryLength { return minScoreShortQuery }
        if count <= mediumQueryLength { return minScoreMediumQuery }
        return minScore
    }

    nonisolated func maxDistance(for query: String) -> Double {
        let clamped = max(-1.0, min(1.0, minimumScore(for: query)))
        return sqrt(max(0, 2.0 * (1.0 - clamped)))
    }

    private nonisolated static let latin1FoldTable: [UInt8] = [
        97, 97, 97, 97, 97, 97, 0, 99, 101, 101, 101, 101, 105, 105, 105, 105,
        0, 110, 111, 111, 111, 111, 111, 0, 0, 117, 117, 117, 117, 121, 0, 0,
        97, 97, 97, 97, 97, 97, 0, 99, 101, 101, 101, 101, 105, 105, 105, 105,
        0, 110, 111, 111, 111, 111, 111, 0, 0, 117, 117, 117, 117, 121, 0, 121
    ]

    @inline(__always) private nonisolated static func isASCIIWhitespace(_ b: UInt8) -> Bool { (b &- 9) <= 4 || b == 32 }
    @inline(__always) private nonisolated static func lowerASCII(_ b: UInt8) -> UInt8 { (b &- 65) <= 25 ? (b | 0x20) : b }

    @inline(__always)
    private nonisolated static func isCJKU4E00U9FFF(_ buf: UnsafePointer<UInt8>, _ i: Int, _ len: Int) -> Bool {
        guard i &+ 2 < len, (buf[i &+ 2] & 0xC0) == 0x80 else { return false }
        let b0 = buf[i], b1 = buf[i &+ 1]
        return (b0 == 0xE4 && b1 >= 0xB8 && b1 <= 0xBF) || (b0 >= 0xE5 && b0 <= 0xE9 && (b1 & 0xC0) == 0x80)
    }

    @inline(__always)
    private nonisolated static func isU3000(_ buf: UnsafePointer<UInt8>, _ i: Int, _ len: Int) -> Bool {
        i &+ 2 < len && buf[i] == 0xE3 && buf[i &+ 1] == 0x80 && buf[i &+ 2] == 0x80
    }

    @inline(__always)
    private nonisolated static func trimASCIIAndU3000(_ src: UnsafePointer<UInt8>, count: Int) -> (start: Int, end: Int) {
        var s = 0, e = count
        while s < e {
            if isASCIIWhitespace(src[s]) { s &+= 1 }
            else if isU3000(src, s, e) { s &+= 3 }
            else { break }
        }
        while e > s {
            if isASCIIWhitespace(src[e &- 1]) { e &-= 1 }
            else if src[e &- 1] == 0x80 && e >= s &+ 3 && src[e &- 3] == 0xE3 && src[e &- 2] == 0x80 { e &-= 3 }
            else { break }
        }
        return (s, e)
    }

    @inline(__always)
    private nonisolated static func isPureASCIINEON(_ buf: UnsafePointer<UInt8>, count: Int) -> Bool {
        #if DECK_NEON_KERNELS
        return deck_is_ascii_neon(buf, count) != 0
        #else
        if count < 16 { var acc: UInt8 = 0; for i in 0..<count { acc |= buf[i] }; return (acc & 0x80) == 0 }
        let raw = UnsafeRawPointer(buf)
        var pos = 0, or0 = SIMD16<UInt8>.zero, or1 = SIMD16<UInt8>.zero, or2 = SIMD16<UInt8>.zero, or3 = SIMD16<UInt8>.zero
        while pos + 64 <= count {
            let chunkEnd = min(pos + 4096, count & ~63)
            while pos < chunkEnd {
                or0 |= raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self)
                or1 |= raw.loadUnaligned(fromByteOffset: pos &+ 16, as: SIMD16<UInt8>.self)
                or2 |= raw.loadUnaligned(fromByteOffset: pos &+ 32, as: SIMD16<UInt8>.self)
                or3 |= raw.loadUnaligned(fromByteOffset: pos &+ 48, as: SIMD16<UInt8>.self)
                pos &+= 64
            }
            if (((or0 | or1) | (or2 | or3)).max() & 0x80) != 0 { return false }
        }
        var acc = (or0 | or1) | (or2 | or3)
        while pos + 16 <= count { acc |= raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self); pos &+= 16 }
        if pos < count { acc |= raw.loadUnaligned(fromByteOffset: count &- 16, as: SIMD16<UInt8>.self) }
        return (acc.max() & 0x80) == 0
        #endif
    }

    @inline(__always)
    private nonisolated static func containsByteNEON(_ buf: UnsafePointer<UInt8>, count: Int, target: UInt8) -> Bool {
        if count < 16 { for i in 0..<count where buf[i] == target { return true }; return false }
        let raw = UnsafeRawPointer(buf), vt = SIMD16<UInt8>(repeating: target)
        var pos = 0
        while pos + 64 <= count {
            let m0 = raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self) .== vt
            let m1 = raw.loadUnaligned(fromByteOffset: pos &+ 16, as: SIMD16<UInt8>.self) .== vt
            let m2 = raw.loadUnaligned(fromByteOffset: pos &+ 32, as: SIMD16<UInt8>.self) .== vt
            let m3 = raw.loadUnaligned(fromByteOffset: pos &+ 48, as: SIMD16<UInt8>.self) .== vt
            if any((m0 .| m1) .| (m2 .| m3)) { return true }
            pos &+= 64
        }
        while pos + 16 <= count { if any(raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self) .== vt) { return true }; pos &+= 16 }
        return pos < count && any(raw.loadUnaligned(fromByteOffset: count &- 16, as: SIMD16<UInt8>.self) .== vt)
    }

    @inline(__always)
    private nonisolated static func verifyInterior(_ hay: UnsafePointer<UInt8>, _ pos: Int, _ needle: UnsafePointer<UInt8>, _ needleLen: Int, ci: Bool) -> Bool {
        if !ci { return needleLen <= 2 || memcmp(hay + (pos &+ 1), needle + 1, needleLen &- 1) == 0 }
        for k in 1..<needleLen where lowerASCII(hay[pos &+ k]) != needle[k] { return false }
        return true
    }

    @inline(__always)
    private nonisolated static func checkAnchorMask(_ hay: UnsafePointer<UInt8>, _ basePos: Int, _ mask: SIMDMask<SIMD16<Int8>>, _ needle: UnsafePointer<UInt8>, _ needleLen: Int, ci: Bool) -> Bool {
        #if _endian(little)
        let bits = unsafeBitCast(mask, to: SIMD2<UInt64>.self)
        var lo = bits[0]
        while lo != 0 {
            let lane = lo.trailingZeroBitCount >> 3
            if verifyInterior(hay, basePos &+ lane, needle, needleLen, ci: ci) { return true }
            lo &= ~(UInt64(0xFF) << (lane << 3))
        }
        var hi = bits[1]
        while hi != 0 {
            let lane = 8 &+ (hi.trailingZeroBitCount >> 3)
            if verifyInterior(hay, basePos &+ lane, needle, needleLen, ci: ci) { return true }
            hi &= ~(UInt64(0xFF) << ((lane &- 8) << 3))
        }
        return false
        #else
        for lane in 0..<16 where mask[lane] { if verifyInterior(hay, basePos &+ lane, needle, needleLen, ci: ci) { return true } }
        return false
        #endif
    }

    @inline(__always)
    private nonisolated static func secondAnchor(_ needle: UnsafePointer<UInt8>, _ len: Int, first: UInt8) -> (Int, UInt8) {
        var off = len &- 1, byte = needle[off]
        if byte == first && len > 2 {
            var k = len &- 2
            while k >= 1 { if needle[k] != first { off = k; byte = needle[k]; break }; k &-= 1 }
        }
        return (off, byte)
    }

    private nonisolated static func containsExactBytesNEON(_ hay: UnsafePointer<UInt8>, hayLen: Int, needle: UnsafePointer<UInt8>, needleLen: Int) -> Bool {
        guard needleLen > 0, hayLen >= needleLen else { return false }
        let first = needle[0]
        if needleLen == 1 { return containsByteNEON(hay, count: hayLen, target: first) }
        let (a2Off, a2) = secondAnchor(needle, needleLen, first: first)
        let scanLimit = hayLen &- needleLen &+ 1
        if scanLimit < 16 {
            for pos in 0..<scanLimit where hay[pos] == first && hay[pos &+ a2Off] == a2 && verifyInterior(hay, pos, needle, needleLen, ci: false) { return true }
            return false
        }
        let raw = UnsafeRawPointer(hay), vf = SIMD16<UInt8>(repeating: first), va2 = SIMD16<UInt8>(repeating: a2)
        var pos = 0
        while pos + 16 <= scanLimit {
            let m = (raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self) .== vf) .& (raw.loadUnaligned(fromByteOffset: pos &+ a2Off, as: SIMD16<UInt8>.self) .== va2)
            if any(m) && checkAnchorMask(hay, pos, m, needle, needleLen, ci: false) { return true }
            pos &+= 16
        }
        if pos < scanLimit {
            let tail = scanLimit &- 16
            let m = (raw.loadUnaligned(fromByteOffset: tail, as: SIMD16<UInt8>.self) .== vf) .& (raw.loadUnaligned(fromByteOffset: tail &+ a2Off, as: SIMD16<UInt8>.self) .== va2)
            if any(m) && checkAnchorMask(hay, tail, m, needle, needleLen, ci: false) { return true }
        }
        return false
    }

    /// Returns 1 (found, confirmed ASCII), 0 (not found, confirmed ASCII), or -1 (non-ASCII present).
    private nonisolated static func ciContainsASCIINEON(_ hay: UnsafePointer<UInt8>, hayLen: Int, needle: UnsafePointer<UInt8>, needleLen: Int) -> Int32 {
        if needleLen == 0 || hayLen < needleLen { return isPureASCIINEON(hay, count: hayLen) ? 0 : -1 }
        let first = needle[0], fMask: UInt8 = (first &- 97) <= 25 ? 0x20 : 0x00
        let (a2Off, a2) = needleLen == 1 ? (0, first) : secondAnchor(needle, needleLen, first: first)
        let a2Mask: UInt8 = (a2 &- 97) <= 25 ? 0x20 : 0x00
        let scanLimit = hayLen &- needleLen &+ 1
        if scanLimit < 16 {
            guard isPureASCIINEON(hay, count: hayLen) else { return -1 }
            for pos in 0..<scanLimit where (hay[pos] | fMask) == first && (hay[pos &+ a2Off] | a2Mask) == a2 {
                if needleLen == 1 || verifyInterior(hay, pos, needle, needleLen, ci: true) { return 1 }
            }
            return 0
        }
        let raw = UnsafeRawPointer(hay), vf = SIMD16<UInt8>(repeating: first), vfM = SIMD16<UInt8>(repeating: fMask)
        let va2 = SIMD16<UInt8>(repeating: a2), va2M = SIMD16<UInt8>(repeating: a2Mask)
        var orAcc = SIMD16<UInt8>.zero, pos = 0, checkedEnd = 0, found: Int32 = 0
        while pos + 16 <= scanLimit {
            let v = raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self)
            orAcc |= v; checkedEnd = pos &+ 16
            let m: SIMDMask<SIMD16<Int8>> = needleLen == 1 ? ((v | vfM) .== vf)
                : (((v | vfM) .== vf) .& ((raw.loadUnaligned(fromByteOffset: pos &+ a2Off, as: SIMD16<UInt8>.self) | va2M) .== va2))
            if any(m) && (needleLen == 1 || checkAnchorMask(hay, pos, m, needle, needleLen, ci: true)) { found = 1; break }
            pos &+= 16
        }
        if found == 0 && pos < scanLimit {
            let tail = scanLimit &- 16, v = raw.loadUnaligned(fromByteOffset: tail, as: SIMD16<UInt8>.self)
            orAcc |= v; checkedEnd = scanLimit
            let m: SIMDMask<SIMD16<Int8>> = needleLen == 1 ? ((v | vfM) .== vf)
                : (((v | vfM) .== vf) .& ((raw.loadUnaligned(fromByteOffset: tail &+ a2Off, as: SIMD16<UInt8>.self) | va2M) .== va2))
            if any(m) && (needleLen == 1 || checkAnchorMask(hay, tail, m, needle, needleLen, ci: true)) { found = 1 }
        }
        if (orAcc.max() & 0x80) != 0 { return -1 }
        if checkedEnd < hayLen && !isPureASCIINEON(hay + checkedEnd, count: hayLen &- checkedEnd) { return -1 }
        return found
    }

    /// Tier-2 UTF-8 lexicalKey normalizer (non-aliasing: `dst` must not alias `buf`).
    private nonisolated static func normalizeTrimmedTier2UTF8(_ buf: UnsafePointer<UInt8>, len: Int, dst: UnsafeMutablePointer<UInt8>) -> (outLen: Int, charCount: Int)? {
        let fold = latin1FoldTable
        var i = 0, out = 0, chars = 0, lastWasSpace = false
        while i < len {
            let b = buf[i]
            if b < 0x80 {
                if !(b == 0x0A && i > 0 && buf[i &- 1] == 0x0D) { chars &+= 1 }
                if isASCIIWhitespace(b) { if !lastWasSpace { dst[out] = 0x20; out &+= 1; lastWasSpace = true } }
                else { dst[out] = lowerASCII(b); out &+= 1; lastWasSpace = false }
                i &+= 1
            } else if b == 0xC3 && i &+ 1 < len && (buf[i &+ 1] & 0xC0) == 0x80 {
                let f = fold[Int(buf[i &+ 1] &- 0x80)]; if f == 0 { return nil }
                dst[out] = f; out &+= 1; lastWasSpace = false; chars &+= 1; i &+= 2
            } else if isCJKU4E00U9FFF(buf, i, len) {
                dst[out] = buf[i]; dst[out &+ 1] = buf[i &+ 1]; dst[out &+ 2] = buf[i &+ 2]; out &+= 3; lastWasSpace = false; chars &+= 1; i &+= 3
            } else if isU3000(buf, i, len) {
                if !lastWasSpace { dst[out] = 0x20; out &+= 1; lastWasSpace = true }; chars &+= 1; i &+= 3
            } else { return nil }
        }
        return (out, chars)
    }

    /// Tier-2 UTF-8 folding without whitespace collapse (matches Foundation en_US_POSIX folding).
    private nonisolated static func foldTier2UTF8(_ buf: UnsafePointer<UInt8>, len: Int, dst: UnsafeMutablePointer<UInt8>) -> (outLen: Int, charCount: Int, isPureASCII: Bool)? {
        let fold = latin1FoldTable
        var i = 0, out = 0, chars = 0, pureASCII = true
        while i < len {
            let b = buf[i]
            if b < 0x80 {
                if !(b == 0x0A && i > 0 && buf[i &- 1] == 0x0D) { chars &+= 1 }
                dst[out] = lowerASCII(b); out &+= 1; i &+= 1
            } else if b == 0xC3 && i &+ 1 < len && (buf[i &+ 1] & 0xC0) == 0x80 {
                let f = fold[Int(buf[i &+ 1] &- 0x80)]; if f == 0 { return nil }
                dst[out] = f; out &+= 1; chars &+= 1; i &+= 2
            } else if isCJKU4E00U9FFF(buf, i, len) || isU3000(buf, i, len) {
                pureASCII = false; dst[out] = buf[i]; dst[out &+ 1] = buf[i &+ 1]; dst[out &+ 2] = buf[i &+ 2]; out &+= 3; chars &+= 1; i &+= 3
            } else { return nil }
        }
        return (out, chars, pureASCII)
    }

    /// Normalizes an already-trimmed slice `buf[0..<len]` into non-aliasing `dst[0..<len]`.
    private nonisolated static func normalizeTrimmedFast(_ buf: UnsafePointer<UInt8>, len: Int, dst: UnsafeMutablePointer<UInt8>) -> (outLen: Int, charCount: Int, wasPureASCII: Bool)? {
        if len == 0 { return (0, 0, true) }
        var i = 0, out = 0, lastWasSpace = false
        if len >= 16 {
            let raw = UnsafeRawPointer(buf), rawDst = UnsafeMutableRawPointer(dst)
            let v9 = SIMD16<UInt8>(repeating: 9), v4 = SIMD16<UInt8>(repeating: 4), vSp = SIMD16<UInt8>(repeating: 0x20)
            let vA = SIMD16<UInt8>(repeating: 65), v25 = SIMD16<UInt8>(repeating: 25)
            var orAcc = SIMD16<UInt8>.zero
            while i + 16 <= len {
                let v = raw.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                orAcc |= v
                let isCtrlWs = (v &- v9) .<= v4, isSp = v .== vSp
                #if _endian(little)
                let spBits = unsafeBitCast(isSp, to: SIMD2<UInt64>.self)
                let hasAdjSp = (lastWasSpace && (spBits[0] & 0xFF) != 0) || ((spBits[0] & (spBits[0] << 8)) != 0)
                    || (((spBits[0] >> 56) & spBits[1] & 0xFF) != 0) || ((spBits[1] & (spBits[1] << 8)) != 0)
                #else
                var hasAdjSp = lastWasSpace && (buf[i] == 0x20)
                if !hasAdjSp && any(isSp) { for k in 1..<16 where buf[i &+ k] == 0x20 && buf[i &+ k &- 1] == 0x20 { hasAdjSp = true; break } }
                #endif
                if !any(isCtrlWs) && !hasAdjSp {
                    rawDst.storeBytes(of: v.replacing(with: v | vSp, where: (v &- vA) .<= v25), toByteOffset: out, as: SIMD16<UInt8>.self)
                    out &+= 16; lastWasSpace = (dst[out &- 1] == 0x20); i &+= 16
                } else {
                    for k in 0..<16 {
                        let b = buf[i &+ k]
                        if b >= 0x80 { return normalizeTrimmedTier2UTF8(buf, len: len, dst: dst).map { ($0.outLen, $0.charCount, false) } }
                        if isASCIIWhitespace(b) { if !lastWasSpace { dst[out] = 0x20; out &+= 1; lastWasSpace = true } }
                        else { dst[out] = lowerASCII(b); out &+= 1; lastWasSpace = false }
                    }
                    i &+= 16
                }
            }
            if (orAcc.max() & 0x80) != 0 { return normalizeTrimmedTier2UTF8(buf, len: len, dst: dst).map { ($0.outLen, $0.charCount, false) } }
        }
        while i < len {
            let b = buf[i]
            if b >= 0x80 { return normalizeTrimmedTier2UTF8(buf, len: len, dst: dst).map { ($0.outLen, $0.charCount, false) } }
            if isASCIIWhitespace(b) { if !lastWasSpace { dst[out] = 0x20; out &+= 1; lastWasSpace = true } }
            else { dst[out] = lowerASCII(b); out &+= 1; lastWasSpace = false }
            i &+= 1
        }
        return (out, len, true)
    }

    @inline(__always)
    private nonisolated static func asciiCIEqual(_ a: UnsafePointer<UInt8>, _ bLower: UnsafePointer<UInt8>, count: Int) -> Bool {
        for i in 0..<count where lowerASCII(a[i]) != bLower[i] { return false }
        return true
    }

    private nonisolated static func lexicalKey(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let fast: String? = text.utf8.withContiguousStorageIfAvailable { bytes -> String? in
            guard let base = bytes.baseAddress else { return "" }
            #if DECK_NEON_KERNELS
            let count = bytes.count
            var outLen: Int64 = -1
            let built = String(unsafeUninitializedCapacity: count) { dstBuf in
                guard let dst = dstBuf.baseAddress else { return 0 }
                outLen = deck_lexical_key_ascii_neon(base, count, dst, count)
                return outLen >= 0 ? Int(outLen) : 0
            }
            return outLen >= 0 ? built : nil
            #else
            let (s, e) = trimASCIIAndU3000(base, count: bytes.count)
            let tLen = e &- s
            if tLen == 0 { return "" }
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: tLen) { dstBuf -> String? in
                guard let dst = dstBuf.baseAddress, let norm = normalizeTrimmedFast(base + s, len: tLen, dst: dst) else { return nil }
                return String(decoding: UnsafeBufferPointer(start: dst, count: norm.outLen), as: UTF8.self)
            }
            #endif
        } ?? nil
        if let fast { return fast }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let folded = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: posixLocale)
        var result = String(); result.reserveCapacity(folded.utf8.count)
        var pendingWhitespace = false
        for scalar in folded.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { pendingWhitespace = !result.isEmpty; continue }
            if pendingWhitespace { result.append(" "); pendingWhitespace = false }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    private nonisolated static func lexicalKeyMatchFast(
        _ text: UnsafePointer<UInt8>, _ textLen: Int, _ qkey: UnsafePointer<UInt8>, _ qkeyLen: Int,
        _ qkeyIsASCII: Bool, _ qkeyNoSpace: Bool, checkEqual: Bool
    ) -> Int32 {
        let (s, e) = trimASCIIAndU3000(text, count: textLen)
        let tLen = e &- s
        if tLen == 0 { return qkeyLen == 0 ? 2 : 0 }
        let tPtr = text + s
        if qkeyIsASCII && qkeyNoSpace && qkeyLen > 0 {
            if checkEqual && tLen == qkeyLen && isPureASCIINEON(tPtr, count: tLen) {
                return asciiCIEqual(tPtr, qkey, count: tLen) ? 2 : 0
            }
            let direct = ciContainsASCIINEON(tPtr, hayLen: tLen, needle: qkey, needleLen: qkeyLen)
            if direct >= 0 { return direct }
        } else if (qkeyLen == 0 || tLen < qkeyLen || !qkeyIsASCII) && isPureASCIINEON(tPtr, count: tLen) {
            return 0
        }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: tLen) { dstBuf -> Int32 in
            guard let dst = dstBuf.baseAddress, let norm = normalizeTrimmedFast(tPtr, len: tLen, dst: dst) else { return -1 }
            if checkEqual && norm.outLen == qkeyLen && memcmp(dst, qkey, qkeyLen) == 0 { return 2 }
            return (qkeyLen > 0 && norm.outLen >= qkeyLen && containsExactBytesNEON(dst, hayLen: norm.outLen, needle: qkey, needleLen: qkeyLen)) ? 1 : 0
        }
    }

    private nonisolated static func lexicalEqualsFast(
        _ text: UnsafePointer<UInt8>, _ textLen: Int, _ qkey: UnsafePointer<UInt8>, _ qkeyLen: Int,
        _ qkeyChars: Int, _ qkeyIsASCII: Bool, _ qkeyNoSpace: Bool
    ) -> Int32 {
        let (s, e) = trimASCIIAndU3000(text, count: textLen)
        let tLen = e &- s
        if tLen == 0 { return 0 }
        let tPtr = text + s, exactLimit = max(qkeyChars &* 4, qkeyChars &+ 64)
        if qkeyIsASCII && qkeyNoSpace && qkeyLen > 0 && isPureASCIINEON(tPtr, count: tLen) {
            if tLen > exactLimit { return containsByteNEON(tPtr, count: tLen, target: 0x0D) ? -1 : 0 }
            return (tLen == qkeyLen && asciiCIEqual(tPtr, qkey, count: tLen)) ? 1 : 0
        }
        if (tLen > exactLimit || qkeyLen == 0 || tLen < qkeyLen || !qkeyIsASCII) && isPureASCIINEON(tPtr, count: tLen) {
            if tLen > exactLimit { return containsByteNEON(tPtr, count: tLen, target: 0x0D) ? -1 : 0 }
            return 0
        }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: tLen) { dstBuf -> Int32 in
            guard let dst = dstBuf.baseAddress, let norm = normalizeTrimmedFast(tPtr, len: tLen, dst: dst) else { return -1 }
            if !norm.wasPureASCII && norm.charCount > exactLimit { return 0 }
            return (norm.outLen == qkeyLen && memcmp(dst, qkey, qkeyLen) == 0) ? 1 : 0
        }
    }

    private nonisolated static func foldAndContainsTier2(
        _ text: UnsafePointer<UInt8>, _ textLen: Int, _ needle: UnsafePointer<UInt8>, _ needleLen: Int
    ) -> Int32 {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: max(1, textLen)) { fb -> Int32 in
            guard let fd = fb.baseAddress, let f = foldTier2UTF8(text, len: textLen, dst: fd) else { return -1 }
            return (f.outLen >= needleLen && containsExactBytesNEON(fd, hayLen: f.outLen, needle: needle, needleLen: needleLen)) ? 1 : 0
        }
    }

    private nonisolated static func lexicalContainsFast(
        _ text: UnsafePointer<UInt8>, _ textLen: Int, _ qkey: UnsafePointer<UInt8>, _ qkeyLen: Int,
        _ qkeyChars: Int, _ qkeyIsASCII: Bool, _ qkeyNoSpace: Bool,
        _ fq: UnsafePointer<UInt8>, _ fqLen: Int, _ fqIsASCII: Bool, _ fqEqualsQKey: Bool
    ) -> Int32 {
        if textLen == 0 { return 0 }
        if fqLen == 0 { return -1 }
        let fallbackLimit = max(qkeyChars &* 8, qkeyChars &+ 128)
        if fqIsASCII {
            let direct = ciContainsASCIINEON(text, hayLen: textLen, needle: fq, needleLen: fqLen)
            if direct == 1 { return 1 }
            if direct == 0 {
                if qkeyIsASCII && qkeyNoSpace && fqEqualsQKey { return 0 }
                if textLen > fallbackLimit { return containsByteNEON(text, count: textLen, target: 0x0D) ? -1 : 0 }
                if qkeyLen == 0 || !qkeyIsASCII { return 0 }
                if qkeyNoSpace { return ciContainsASCIINEON(text, hayLen: textLen, needle: qkey, needleLen: qkeyLen) == 1 ? 1 : 0 }
                let (s, e) = trimASCIIAndU3000(text, count: textLen)
                let tLen = e &- s
                if tLen < qkeyLen { return 0 }
                return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: tLen) { dstBuf -> Int32 in
                    guard let dst = dstBuf.baseAddress, let norm = normalizeTrimmedFast(text + s, len: tLen, dst: dst) else { return -1 }
                    return (norm.outLen >= qkeyLen && containsExactBytesNEON(dst, hayLen: norm.outLen, needle: qkey, needleLen: qkeyLen)) ? 1 : 0
                }
            }
        } else if !qkeyIsASCII && isPureASCIINEON(text, count: textLen) {
            return 0
        }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: textLen) { foldedBuf -> Int32 in
            guard let fDst = foldedBuf.baseAddress, let folded = foldTier2UTF8(text, len: textLen, dst: fDst) else { return -1 }
            if folded.outLen >= fqLen && containsExactBytesNEON(fDst, hayLen: folded.outLen, needle: fq, needleLen: fqLen) { return 1 }
            if folded.charCount > fallbackLimit || qkeyLen == 0 { return 0 }
            let (s, e) = trimASCIIAndU3000(text, count: textLen)
            guard let norm = normalizeTrimmedTier2UTF8(text + s, len: e &- s, dst: fDst) else { return -1 }
            return (norm.outLen >= qkeyLen && containsExactBytesNEON(fDst, hayLen: norm.outLen, needle: qkey, needleLen: qkeyLen)) ? 1 : 0
        }
    }

    private nonisolated static func evaluateLexicalStrengthPointers(
        tPtr: UnsafePointer<UInt8>, tLen: Int, tiPtr: UnsafePointer<UInt8>, tiLen: Int, aPtr: UnsafePointer<UInt8>, aLen: Int,
        qkBase: UnsafePointer<UInt8>, qkLen: Int, qkChars: Int, qkIsASCII: Bool, qkNoSpace: Bool,
        fqDst: UnsafePointer<UInt8>, fqLen: Int, fqIsASCII: Bool, fqEqualsQKey: Bool
    ) -> Int? {
        let sameTitleText = (tiLen == tLen) && (tiPtr == tPtr || (tiLen > 0 && memcmp(tiPtr, tPtr, tiLen) == 0))
        let titleRC: Int32 = tiLen == 0 ? 0 : lexicalKeyMatchFast(tiPtr, tiLen, qkBase, qkLen, qkIsASCII, qkNoSpace, checkEqual: true)
        if titleRC < 0 { return nil }; if titleRC == 2 { return 4 }
        if !sameTitleText {
            let eqRC = lexicalEqualsFast(tPtr, tLen, qkBase, qkLen, qkChars, qkIsASCII, qkNoSpace)
            if eqRC < 0 { return nil }; if eqRC == 1 { return 4 }
        }
        if titleRC == 1 { return 3 }
        if sameTitleText {
            if tLen > 0 {
                if fqIsASCII {
                    let d = ciContainsASCIINEON(tPtr, hayLen: tLen, needle: fqDst, needleLen: fqLen)
                    if d == 1 { return 2 }
                    if d < 0 {
                        let hit = foldAndContainsTier2(tPtr, tLen, fqDst, fqLen)
                        if hit < 0 { return nil }; if hit == 1 { return 2 }
                    }
                } else if !(!qkIsASCII && isPureASCIINEON(tPtr, count: tLen)) {
                    let hit = foldAndContainsTier2(tPtr, tLen, fqDst, fqLen)
                    if hit < 0 { return nil }; if hit == 1 { return 2 }
                }
            }
        } else {
            let contRC = lexicalContainsFast(tPtr, tLen, qkBase, qkLen, qkChars, qkIsASCII, qkNoSpace, fqDst, fqLen, fqIsASCII, fqEqualsQKey)
            if contRC < 0 { return nil }; if contRC == 1 { return 2 }
        }
        let appRC = aLen == 0 ? 0 : lexicalKeyMatchFast(aPtr, aLen, qkBase, qkLen, qkIsASCII, qkNoSpace, checkEqual: false)
        return appRC < 0 ? nil : (appRC >= 1 ? 1 : 0)
    }

    private nonisolated static func lexicalMatchStrengthFast(
        queryKey: String, rawQuery: String, text: String, title: String, appName: String
    ) -> Int? {
        let querySource = rawQuery.isEmpty ? queryKey : rawQuery
        let emptyByte: UInt8 = 0
        #if DECK_NEON_KERNELS
        return queryKey.utf8.withContiguousStorageIfAvailable { qkBuf -> Int? in
            guard let qkBase = qkBuf.baseAddress else { return 0 }
            let qkLen = qkBuf.count
            return querySource.utf8.withContiguousStorageIfAvailable { rqBuf -> Int? in
                text.utf8.withContiguousStorageIfAvailable { tBuf -> Int? in
                    title.utf8.withContiguousStorageIfAvailable { tiBuf -> Int? in
                        appName.utf8.withContiguousStorageIfAvailable { aBuf -> Int? in
                            withUnsafePointer(to: emptyByte) { ep in
                                let tPtr = tBuf.baseAddress ?? ep, tiPtr = tiBuf.baseAddress ?? ep
                                let qkIsASCII = deck_is_ascii_neon(qkBase, qkLen)
                                let samePtr = (tPtr == tiPtr && tBuf.count == tiBuf.count)
                                let qkChars = (qkIsASCII != 0 || samePtr) ? qkLen : queryKey.count
                                let rc = deck_lexical_match_strength_raw_neon(
                                    tPtr, tBuf.count, tiPtr, tiBuf.count,
                                    aBuf.baseAddress ?? ep, aBuf.count, qkBase, qkLen, qkChars, qkIsASCII,
                                    rqBuf.baseAddress ?? ep, rqBuf.count
                                )
                                return rc < 0 ? nil : Int(rc)
                            }
                        } ?? nil
                    } ?? nil
                } ?? nil
            } ?? nil
        } ?? nil
        #else
        return queryKey.utf8.withContiguousStorageIfAvailable { qkBuf -> Int? in
            guard let qkBase = qkBuf.baseAddress else { return 0 }
            let qkLen = qkBuf.count
            let qkIsASCII = isPureASCIINEON(qkBase, count: qkLen)
            let qkChars = qkIsASCII ? qkLen : queryKey.count
            return querySource.utf8.withContiguousStorageIfAvailable { rqBuf -> Int? in
                guard let rqBase = rqBuf.baseAddress else { return nil }
                return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: max(1, rqBuf.count)) { fqBuf -> Int? in
                    guard let fqDst = fqBuf.baseAddress, let fq = foldTier2UTF8(rqBase, len: rqBuf.count, dst: fqDst) else { return nil }
                    let qkNoSpace = qkIsASCII && !containsByteNEON(qkBase, count: qkLen, target: 0x20)
                    let fqEqQK = fq.outLen == qkLen && memcmp(fqDst, qkBase, qkLen) == 0
                    return text.utf8.withContiguousStorageIfAvailable { tBuf -> Int? in
                        title.utf8.withContiguousStorageIfAvailable { tiBuf -> Int? in
                            appName.utf8.withContiguousStorageIfAvailable { aBuf -> Int? in
                                withUnsafePointer(to: emptyByte) { ep in
                                    evaluateLexicalStrengthPointers(
                                        tPtr: tBuf.baseAddress ?? ep, tLen: tBuf.count, tiPtr: tiBuf.baseAddress ?? ep, tiLen: tiBuf.count,
                                        aPtr: aBuf.baseAddress ?? ep, aLen: aBuf.count, qkBase: qkBase, qkLen: qkLen, qkChars: qkChars,
                                        qkIsASCII: qkIsASCII, qkNoSpace: qkNoSpace, fqDst: fqDst, fqLen: fq.outLen, fqIsASCII: fq.isPureASCII, fqEqualsQKey: fqEqQK
                                    )
                                }
                            } ?? nil
                        } ?? nil
                    } ?? nil
                }
            } ?? nil
        } ?? nil
        #endif
    }

    private nonisolated static func lexicalEquals(_ text: String, queryKey: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let exactLimit = max(queryKey.count * 4, queryKey.count + 64)
        guard trimmed.index(trimmed.startIndex, offsetBy: exactLimit + 1, limitedBy: trimmed.endIndex) == nil else { return false }
        return lexicalKey(String(trimmed)) == queryKey
    }

    private nonisolated static func lexicalContains(_ text: String, queryKey: String, rawQuery: String) -> Bool {
        guard !text.isEmpty else { return false }
        let query = rawQuery.isEmpty ? queryKey : rawQuery
        if text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], range: nil, locale: posixLocale) != nil {
            return true
        }
        let fallbackLimit = max(queryKey.count * 8, queryKey.count + 128)
        guard text.index(text.startIndex, offsetBy: fallbackLimit + 1, limitedBy: text.endIndex) == nil else { return false }
        return lexicalKey(text).contains(queryKey)
    }

    @inline(__always)
    private nonisolated static func fusedDotAndNormSquared(_ a: [Float], _ b: [Float], count: Int) -> (dot: Float, normSq: Float) {
        a.withUnsafeBufferPointer { aBuf in
            b.withUnsafeBufferPointer { bBuf in
                guard let pa = aBuf.baseAddress, let pb = bBuf.baseAddress else { return (0, 0) }
                let ra = UnsafeRawPointer(pa), rb = UnsafeRawPointer(pb)
                var d0 = SIMD4<Float>.zero, d1 = SIMD4<Float>.zero, d2 = SIMD4<Float>.zero, d3 = SIMD4<Float>.zero
                var n0 = SIMD4<Float>.zero, n1 = SIMD4<Float>.zero, n2 = SIMD4<Float>.zero, n3 = SIMD4<Float>.zero
                var i = 0
                let n16 = count & ~15
                while i < n16 {
                    let o = i &* 4
                    let a0 = ra.loadUnaligned(fromByteOffset: o, as: SIMD4<Float>.self), b0 = rb.loadUnaligned(fromByteOffset: o, as: SIMD4<Float>.self)
                    d0.addProduct(a0, b0); n0.addProduct(a0, a0)
                    let a1 = ra.loadUnaligned(fromByteOffset: o &+ 16, as: SIMD4<Float>.self), b1 = rb.loadUnaligned(fromByteOffset: o &+ 16, as: SIMD4<Float>.self)
                    d1.addProduct(a1, b1); n1.addProduct(a1, a1)
                    let a2 = ra.loadUnaligned(fromByteOffset: o &+ 32, as: SIMD4<Float>.self), b2 = rb.loadUnaligned(fromByteOffset: o &+ 32, as: SIMD4<Float>.self)
                    d2.addProduct(a2, b2); n2.addProduct(a2, a2)
                    let a3 = ra.loadUnaligned(fromByteOffset: o &+ 48, as: SIMD4<Float>.self), b3 = rb.loadUnaligned(fromByteOffset: o &+ 48, as: SIMD4<Float>.self)
                    d3.addProduct(a3, b3); n3.addProduct(a3, a3)
                    i &+= 16
                }
                let ds = (d0 + d1) + (d2 + d3), ns = (n0 + n1) + (n2 + n3)
                var dot = (ds[0] + ds[1]) + (ds[2] + ds[3]), normSq = (ns[0] + ns[1]) + (ns[2] + ns[3])
                while i < count { let va = pa[i]; dot += va * pb[i]; normSq += va * va; i &+= 1 }
                return (dot, normSq)
            }
        }
    }

    private nonisolated func scheduleEmbeddingRelease() {
        let workItem = embeddingReleaseLock.withLock {
            cancelEmbeddingReleaseLocked()
            let generation = embeddingReleaseGeneration
            let workItem = DispatchWorkItem { [weak self] in self?.releaseIdleEmbeddings(generation: generation) }
            embeddingReleaseWorkItem = workItem; return workItem
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + embeddingReleaseDelay, execute: workItem)
    }

    private nonisolated func cancelEmbeddingRelease() { embeddingReleaseLock.withLock { cancelEmbeddingReleaseLocked() } }
    private nonisolated func cancelEmbeddingReleaseLocked() {
        embeddingReleaseGeneration &+= 1; embeddingReleaseWorkItem?.cancel(); embeddingReleaseWorkItem = nil
    }

    private nonisolated func releaseIdleEmbeddings(generation: UInt64) {
        let models = embeddingLock.withLock {
            let shouldRelease = embeddingReleaseLock.withLock {
                guard embeddingReleaseGeneration == generation else { return false }
                embeddingReleaseWorkItem = nil; return true
            }
            return shouldRelease ? takeEmbeddingsLocked() : nil
        }
        withExtendedLifetime(models) {}
    }

    nonisolated func releaseEmbeddingsForClosedPanel() {
        guard !Task.isCancelled, defersItemEmbedding, embeddingLock.try() else { return }
        let models: LoadedEmbeddings? = embeddingReleaseLock.withLock {
            guard !Task.isCancelled, defersItemEmbedding, let models = takeEmbeddingsLocked() else { return nil }
            cancelEmbeddingReleaseLocked(); return models
        }
        embeddingLock.unlock(); withExtendedLifetime(models) {}
    }

    private typealias LoadedEmbeddings = (NLEmbedding?, NLEmbedding?, NLEmbedding?)

    private nonisolated func takeEmbeddingsLocked() -> LoadedEmbeddings? {
        guard englishEmbedding != nil || chineseEmbedding != nil || chineseWordEmbedding != nil else { return nil }
        let models = (englishEmbedding, chineseEmbedding, chineseWordEmbedding)
        modelGeneration &+= 1; englishEmbedding = nil; chineseEmbedding = nil; chineseWordEmbedding = nil
        return models
    }

    private nonisolated func vectorNorm(_ v: [Float]) -> Float {
        guard !v.isEmpty else { return 0 }
        var sumSquares: Float = 0; vDSP_svesq(v, 1, &sumSquares, vDSP_Length(v.count)); return sqrt(sumSquares)
    }

    private nonisolated func sgemvRowMajor(matrix: [Float], rows: Int, cols: Int, vector: [Float], result: inout [Float]) {
        guard rows > 0, cols > 0, vector.count == cols else { return }
        if result.count < rows { result = Array(repeating: 0, count: rows) }
        matrix.withUnsafeBufferPointer { a in vector.withUnsafeBufferPointer { x in result.withUnsafeMutableBufferPointer { y in
            guard let A = a.baseAddress, let xp = x.baseAddress, let yp = y.baseAddress else { return }
            vDSP_mmul(A, 1, xp, 1, yp, 1, vDSP_Length(rows), 1, vDSP_Length(cols))
        }}}
    }
}
