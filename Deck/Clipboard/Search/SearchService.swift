// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Hybrid Search Service
// Supports Exact / Fuzzy / Regex / Mixed search modes

import Foundation

#if canImport(AppKit)
import AppKit
#endif

// MARK: - Search Result

nonisolated struct SearchMatch {
    let item: ClipboardItem
    var score: Double?
    var matchRanges: [Range<String.Index>]

    init(item: ClipboardItem, score: Double? = nil, matchRanges: [Range<String.Index>] = []) {
        self.item = item
        self.score = score
        self.matchRanges = matchRanges
    }
}

struct SearchSnapshot: Sendable {
    let uniqueId: String
    let rowId: Int64
    let timestamp: Int64
    let title: String
    let text: String
    let appName: String
}

// MARK: - Search Service

nonisolated final class SearchService: @unchecked Sendable {
    nonisolated static let shared = SearchService()

    nonisolated private let fuse = FuseSearch(threshold: 0.6)

    private nonisolated final class PreparedTextBox: NSObject, @unchecked Sendable {
        let text: String
        init(_ text: String) {
            self.text = text
        }
    }

    /// Cache prepared lowercased texts across keystrokes to avoid repeated work while typing.
    /// Stores native Swift `String` values inside `PreparedTextBox` so `utf8.withContiguousStorageIfAvailable`
    /// always hits without bridging back from UTF-16 `NSString`.
    nonisolated(unsafe) private let preparedLowercasedTextCache = SearchService.makePreparedTextCache()

    private nonisolated static func makePreparedTextCache() -> NSCache<NSString, PreparedTextBox> {
        let cache = NSCache<NSString, PreparedTextBox>()
        cache.countLimit = 800
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }

    private var sensitiveCacheObservers: [NSObjectProtocol] = []

    private init() {
#if canImport(AppKit)
        // In security mode, clear plaintext cache when the app/session becomes inactive.
        sensitiveCacheObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.willResignActiveNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.invalidateSensitiveCachesIfNeeded()
                }
            }
        )
        sensitiveCacheObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.sessionDidResignActiveNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.invalidateSensitiveCachesIfNeeded()
                }
            }
        )
#endif
    }

    @MainActor
    private func invalidateSensitiveCachesIfNeeded() {
        guard DeckUserDefaults.securityModeEnabled else { return }
        preparedLowercasedTextCache.removeAllObjects()
    }

    func clearPreparedTextCache() {
        preparedLowercasedTextCache.removeAllObjects()
    }

    func invalidatePreparedTextCache(for uniqueId: String) {
        preparedLowercasedTextCache.removeObject(forKey: Self.preparedTextCacheKey(uniqueId, namespace: "item"))
        preparedLowercasedTextCache.removeObject(forKey: Self.preparedTextCacheKey(uniqueId, namespace: "snapshot"))
    }

    nonisolated private static func preparedTextCacheKey(_ uniqueId: String, namespace: String) -> NSString {
        "\(namespace)\u{1e}\(uniqueId)" as NSString
    }

    /// Search items using the specified mode
    /// - Returns: Array of search matches sorted by relevance
    @MainActor
    func search(query: String, within items: [ClipboardItem], mode: SearchMode) -> [SearchMatch] {
        // Frequently called while user is typing; bail out early when cancelled.
        guard !Task.isCancelled else { return [] }
        guard !query.isEmpty else {
            return items.map { SearchMatch(item: $0) }
        }

        switch mode {
        case .exact:
            return exactSearch(query: query, within: items)
        case .fuzzy:
            return fuzzySearch(query: query, within: items)
        case .regex:
            return regexSearch(query: query, within: items)
        case .mixed:
            return mixedSearch(query: query, within: items)
        case .semantic:
            return mixedSearch(query: query, within: items)
        }
    }

    /// Search snapshots off the main actor and return ordered uniqueIds.
    nonisolated func searchUniqueIds(
        query: String,
        within snapshots: [SearchSnapshot],
        mode: SearchMode,
        cachePreparedText: Bool = true
    ) -> [String] {
        guard !Task.isCancelled else { return [] }
        guard !query.isEmpty else { return snapshots.map { $0.uniqueId } }

        switch mode {
        case .exact:
            return exactSearchIds(query: query, within: snapshots)
        case .fuzzy:
            return fuzzySearchIds(query: query, within: snapshots, cachePreparedText: cachePreparedText)
        case .regex:
            return regexSearchIds(query: query, within: snapshots)
        case .mixed, .semantic:
            return mixedSearchIds(query: query, within: snapshots, cachePreparedText: cachePreparedText)
        }
    }

    // MARK: - Exact Search

    @MainActor
    private func exactSearch(query: String, within items: [ClipboardItem]) -> [SearchMatch] {
        var results: [SearchMatch] = []
        results.reserveCapacity(min(items.count, 64))

        for item in items {
            if Task.isCancelled { return [] }
            let searchText = item.searchableText
            if let range = searchText.range(of: query, options: .caseInsensitive) {
                results.append(SearchMatch(item: item, score: 0, matchRanges: [range]))
            }
        }

        return results.sorted { lhs, rhs in
            Self.isMoreRecent(lhs.item, than: rhs.item)
        }
    }

    nonisolated private func exactSearchIds(query: String, within snapshots: [SearchSnapshot]) -> [String] {
        var results: [SearchSnapshot] = []
        results.reserveCapacity(min(snapshots.count, 64))

        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let preparedQuery = Self.prepareExactASCIINeedle(query)
        for snapshot in snapshots {
            if Task.isCancelled { return [] }
            let matches: Bool
            if let preparedQuery {
                matches = Self.containsExactPrepared(preparedQuery, in: snapshot.title, query: query, options: options)
                    || Self.containsExactPrepared(preparedQuery, in: snapshot.appName, query: query, options: options)
                    || Self.containsExactPrepared(preparedQuery, in: snapshot.text, query: query, options: options)
            } else {
                matches = Self.containsExactQuery(query, in: snapshot.title, options: options)
                    || Self.containsExactQuery(query, in: snapshot.appName, options: options)
                    || Self.containsExactQuery(query, in: snapshot.text, options: options)
            }
            if matches {
                results.append(snapshot)
            }
        }

        results.sort { lhs, rhs in
            Self.isMoreRecent(lhs, than: rhs)
        }
        return results.map { $0.uniqueId }
    }

    private nonisolated struct ExactASCIINeedle {
        let bytes: [UInt8]
        let anchor2Offset: Int
        let first: UInt8
        let firstMask: UInt8
        let anchor2: UInt8
        let anchor2Mask: UInt8
    }

    @inline(__always)
    private nonisolated static func lowerASCIIScalar(_ byte: UInt8) -> UInt8 {
        (byte &- 65) <= 25 ? (byte | 0x20) : byte
    }

    @inline(__always)
    private nonisolated static func simdIsByteSearch(_ v: SIMD16<UInt8>) -> SIMDMask<SIMD16<Int8>> {
        ((v &- SIMD16<UInt8>(repeating: 0x20)) .<= SIMD16<UInt8>(repeating: 0x5E))
            .| ((v &- SIMD16<UInt8>(repeating: 0x09)) .<= SIMD16<UInt8>(repeating: 0x01))
    }

    @inline(__always)
    private nonisolated static func validateByteSearchASCII(_ base: UnsafePointer<UInt8>, count: Int) -> Bool {
        if count == 0 { return true }
        if count < 16 {
            var ok = true
            for i in 0..<count {
                if !FuseSearch.isByteSearchCharacter(base[i]) { ok = false; break }
            }
            return ok
        }
        let raw = UnsafeRawPointer(base)
        var pos = 0
        var acc0 = SIMDMask<SIMD16<Int8>>(repeating: true)
        var acc1 = SIMDMask<SIMD16<Int8>>(repeating: true)
        var acc2 = SIMDMask<SIMD16<Int8>>(repeating: true)
        var acc3 = SIMDMask<SIMD16<Int8>>(repeating: true)
        while pos + 64 <= count {
            let chunkEnd = min(pos + 4096, count & ~63)
            while pos < chunkEnd {
                acc0 .&= simdIsByteSearch(raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self))
                acc1 .&= simdIsByteSearch(raw.loadUnaligned(fromByteOffset: pos &+ 16, as: SIMD16<UInt8>.self))
                acc2 .&= simdIsByteSearch(raw.loadUnaligned(fromByteOffset: pos &+ 32, as: SIMD16<UInt8>.self))
                acc3 .&= simdIsByteSearch(raw.loadUnaligned(fromByteOffset: pos &+ 48, as: SIMD16<UInt8>.self))
                pos &+= 64
            }
            if !all((acc0 .& acc1) .& (acc2 .& acc3)) {
                return false
            }
        }
        var acc = (acc0 .& acc1) .& (acc2 .& acc3)
        while pos + 16 <= count {
            acc .&= simdIsByteSearch(raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self))
            pos &+= 16
        }
        if pos < count {
            acc .&= simdIsByteSearch(raw.loadUnaligned(fromByteOffset: count &- 16, as: SIMD16<UInt8>.self))
        }
        return all(acc)
    }

    @inline(__always)
    private nonisolated static func verifyCandidateInterior(
        hay: UnsafePointer<UInt8>,
        pos: Int,
        needle: UnsafePointer<UInt8>,
        needleLen: Int
    ) -> Bool {
        var k = 1
        while k < needleLen {
            if lowerASCIIScalar(hay[pos &+ k]) != needle[k] {
                return false
            }
            k &+= 1
        }
        return true
    }

    @inline(__always)
    private nonisolated static func checkMatchMaskCandidates(
        hay: UnsafePointer<UInt8>,
        basePos: Int,
        matchMask: SIMDMask<SIMD16<Int8>>,
        needle: UnsafePointer<UInt8>,
        needleLen: Int
    ) -> Bool {
        #if _endian(little)
        let bits = unsafeBitCast(matchMask, to: SIMD2<UInt64>.self)
        var lo = bits[0]
        while lo != 0 {
            let lane = lo.trailingZeroBitCount >> 3
            if verifyCandidateInterior(hay: hay, pos: basePos &+ lane, needle: needle, needleLen: needleLen) {
                return true
            }
            lo &= lo &- 1
            // Clear all remaining bits of this matched 0xFF byte.
            lo &= ~(UInt64(0xFF) << (lane << 3))
        }
        var hi = bits[1]
        while hi != 0 {
            let lane = 8 &+ (hi.trailingZeroBitCount >> 3)
            if verifyCandidateInterior(hay: hay, pos: basePos &+ lane, needle: needle, needleLen: needleLen) {
                return true
            }
            hi &= ~(UInt64(0xFF) << ((lane &- 8) << 3))
        }
        return false
        #else
        for lane in 0..<16 where matchMask[lane] {
            if verifyCandidateInterior(hay: hay, pos: basePos &+ lane, needle: needle, needleLen: needleLen) {
                return true
            }
        }
        return false
        #endif
    }

    @inline(__always)
    private nonisolated static func chooseSecondAnchor(
        _ needle: UnsafePointer<UInt8>,
        needleLen: Int,
        first: UInt8
    ) -> (offset: Int, byte: UInt8, mask: UInt8) {
        var offset = needleLen &- 1
        var byte = needle[offset]
        if byte == first && needleLen > 2 {
            var k = needleLen &- 2
            while k >= 1 {
                if needle[k] != first {
                    offset = k
                    byte = needle[k]
                    break
                }
                k &-= 1
            }
        }
        let mask: UInt8 = (byte &- 97) <= 25 ? 0x20 : 0x00
        return (offset, byte, mask)
    }

    private nonisolated static func prepareExactASCIINeedle(_ query: String) -> ExactASCIINeedle? {
        guard let bytes = loweredASCIIBytes(query), !bytes.isEmpty else { return nil }
        let first = bytes[0]
        let firstMask: UInt8 = (first &- 97) <= 25 ? 0x20 : 0x00
        if bytes.count == 1 {
            return ExactASCIINeedle(
                bytes: bytes,
                anchor2Offset: 0,
                first: first,
                firstMask: firstMask,
                anchor2: first,
                anchor2Mask: firstMask
            )
        }
        let anchor2 = bytes.withUnsafeBufferPointer { buf in
            chooseSecondAnchor(buf.baseAddress!, needleLen: buf.count, first: first)
        }
        return ExactASCIINeedle(
            bytes: bytes,
            anchor2Offset: anchor2.offset,
            first: first,
            firstMask: firstMask,
            anchor2: anchor2.byte,
            anchor2Mask: anchor2.mask
        )
    }

    nonisolated static func asciiCaseInsensitiveContains(_ query: String, in text: String) -> Bool? {
        #if DECK_NEON_KERNELS
        let runPair: (UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) -> Bool? = { qBuf, hBuf in
            guard qBuf.count > 0, let qBase = qBuf.baseAddress else { return nil }
            let dummy: UInt8 = 0
            let rc: Int32
            if let hBase = hBuf.baseAddress {
                rc = deck_exact_ascii_contains_neon(hBase, hBuf.count, qBase, qBuf.count)
            } else {
                rc = withUnsafePointer(to: dummy) { deck_exact_ascii_contains_neon($0, 0, qBase, qBuf.count) }
            }
            return rc < 0 ? nil : (rc != 0)
        }
        let withHay: (UnsafeBufferPointer<UInt8>) -> Bool? = { qBuf in
            if let fast = text.utf8.withContiguousStorageIfAvailable({ runPair(qBuf, $0) }) { return fast }
            var tCopy = text
            return tCopy.withUTF8 { runPair(qBuf, $0) }
        }
        if let fast = query.utf8.withContiguousStorageIfAvailable(withHay) { return fast }
        var qCopy = query
        return qCopy.withUTF8(withHay)
        #else
        func runWithQueryBytes(_ qBuf: UnsafeBufferPointer<UInt8>) -> Bool? {
            let qLen = qBuf.count
            guard qLen > 0, let qBase = qBuf.baseAddress else { return nil }
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: qLen) { needleBuf in
                guard let nBase = needleBuf.baseAddress else { return nil }
                for i in 0..<qLen {
                    let b = qBase[i]
                    guard FuseSearch.isByteSearchCharacter(b) else { return nil }
                    nBase[i] = lowerASCIIScalar(b)
                }
                let first = nBase[0]
                let firstMask: UInt8 = (first &- 97) <= 25 ? 0x20 : 0x00
                let anchor2Offset: Int
                let anchor2: UInt8
                let anchor2Mask: UInt8
                if qLen == 1 {
                    anchor2Offset = 0
                    anchor2 = first
                    anchor2Mask = firstMask
                } else {
                    let chosen = chooseSecondAnchor(nBase, needleLen: qLen, first: first)
                    anchor2Offset = chosen.offset
                    anchor2 = chosen.byte
                    anchor2Mask = chosen.mask
                }
                let runHay: (UnsafeBufferPointer<UInt8>) -> Bool? = { hayBuf in
                    guard let hBase = hayBuf.baseAddress else { return false }
                    return asciiContainsBuffer(
                        needle: nBase,
                        needleLen: qLen,
                        anchor2Offset: anchor2Offset,
                        first: first,
                        firstMask: firstMask,
                        anchor2: anchor2,
                        anchor2Mask: anchor2Mask,
                        hay: hBase,
                        hayLen: hayBuf.count
                    )
                }
                if let fast = text.utf8.withContiguousStorageIfAvailable(runHay) {
                    return fast
                }
                var copy = text
                return copy.withUTF8(runHay)
            }
        }
        if let fast = query.utf8.withContiguousStorageIfAvailable(runWithQueryBytes) {
            return fast
        }
        var qCopy = query
        return qCopy.withUTF8(runWithQueryBytes)
        #endif
    }

    nonisolated private static func loweredASCIIBytes(_ text: String) -> [UInt8]? {
        let build: (UnsafeBufferPointer<UInt8>) -> [UInt8]? = { raw in
            var bytes = [UInt8](repeating: 0, count: raw.count)
            for i in 0..<raw.count {
                let b = raw[i]
                guard FuseSearch.isByteSearchCharacter(b) else { return nil }
                bytes[i] = lowerASCIIScalar(b)
            }
            return bytes
        }
        if let fast = text.utf8.withContiguousStorageIfAvailable(build) {
            return fast
        }
        var copy = text
        return copy.withUTF8(build)
    }

    private nonisolated static func asciiContainsBuffer(
        needle: UnsafePointer<UInt8>,
        needleLen: Int,
        anchor2Offset: Int,
        first: UInt8,
        firstMask: UInt8,
        anchor2: UInt8,
        anchor2Mask: UInt8,
        hay: UnsafePointer<UInt8>,
        hayLen: Int
    ) -> Bool? {
        if hayLen < needleLen {
            return validateByteSearchASCII(hay, count: hayLen) ? false : nil
        }

        let v20 = SIMD16<UInt8>(repeating: 0x20)
        let v5e = SIMD16<UInt8>(repeating: 0x5E)
        let vf = SIMD16<UInt8>(repeating: first)
        let vfMask = SIMD16<UInt8>(repeating: firstMask)
        let rawHay = UnsafeRawPointer(hay)

        if needleLen == 1 {
            if hayLen < 16 {
                var ok = true
                var found = false
                for i in 0..<hayLen {
                    let b = hay[i]
                    if !FuseSearch.isByteSearchCharacter(b) { ok = false }
                    if (b | firstMask) == first { found = true }
                }
                return ok ? found : nil
            }

            var validAcc = SIMDMask<SIMD16<Int8>>(repeating: true)
            var pos = 0
            var found = false

            while pos + 64 <= hayLen {
                let v0 = rawHay.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self)
                let v1 = rawHay.loadUnaligned(fromByteOffset: pos &+ 16, as: SIMD16<UInt8>.self)
                let v2 = rawHay.loadUnaligned(fromByteOffset: pos &+ 32, as: SIMD16<UInt8>.self)
                let v3 = rawHay.loadUnaligned(fromByteOffset: pos &+ 48, as: SIMD16<UInt8>.self)

                let ok01 = ((v0 &- v20) .<= v5e) .& ((v1 &- v20) .<= v5e)
                let ok23 = ((v2 &- v20) .<= v5e) .& ((v3 &- v20) .<= v5e)
                validAcc .&= ok01 .& ok23

                let m0 = (v0 | vfMask) .== vf
                let m1 = (v1 | vfMask) .== vf
                let m2 = (v2 | vfMask) .== vf
                let m3 = (v3 | vfMask) .== vf
                pos &+= 64
                if any((m0 .| m1) .| (m2 .| m3)) {
                    found = true
                    break
                }
            }

            if !found {
                while pos + 16 <= hayLen {
                    let v = rawHay.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self)
                    validAcc .&= (v &- v20) .<= v5e
                    pos &+= 16
                    if any((v | vfMask) .== vf) {
                        found = true
                        break
                    }
                }
            }

            if !found && pos < hayLen {
                let v = rawHay.loadUnaligned(fromByteOffset: hayLen &- 16, as: SIMD16<UInt8>.self)
                validAcc .&= (v &- v20) .<= v5e
                pos = hayLen
                if any((v | vfMask) .== vf) {
                    found = true
                }
            }

            if !all(validAcc) {
                if !validateByteSearchASCII(hay, count: hayLen) { return nil }
            } else if pos < hayLen && !validateByteSearchASCII(hay + pos, count: hayLen &- pos) {
                return nil
            }
            return found
        }

        let scanLimit = hayLen &- needleLen &+ 1
        if scanLimit < 16 {
            var found = false
            for pos in 0..<scanLimit {
                if (hay[pos] | firstMask) == first &&
                    (hay[pos &+ anchor2Offset] | anchor2Mask) == anchor2 &&
                    verifyCandidateInterior(hay: hay, pos: pos, needle: needle, needleLen: needleLen) {
                    found = true
                    break
                }
            }
            return validateByteSearchASCII(hay, count: hayLen) ? found : nil
        }

        let va2 = SIMD16<UInt8>(repeating: anchor2)
        let va2Mask = SIMD16<UInt8>(repeating: anchor2Mask)
        var validAcc = SIMDMask<SIMD16<Int8>>(repeating: true)
        var pos = 0
        var validatedEnd = 0
        var found = false

        // 4x16B (64B) unrolled fused printable-ASCII validation + 2-byte masked anchor scan.
        while pos + 64 <= scanLimit {
            let v0 = rawHay.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self)
            let v1 = rawHay.loadUnaligned(fromByteOffset: pos &+ 16, as: SIMD16<UInt8>.self)
            let v2 = rawHay.loadUnaligned(fromByteOffset: pos &+ 32, as: SIMD16<UInt8>.self)
            let v3 = rawHay.loadUnaligned(fromByteOffset: pos &+ 48, as: SIMD16<UInt8>.self)

            let ok01 = ((v0 &- v20) .<= v5e) .& ((v1 &- v20) .<= v5e)
            let ok23 = ((v2 &- v20) .<= v5e) .& ((v3 &- v20) .<= v5e)
            validAcc .&= ok01 .& ok23

            let a0 = rawHay.loadUnaligned(fromByteOffset: pos &+ anchor2Offset, as: SIMD16<UInt8>.self)
            let a1 = rawHay.loadUnaligned(fromByteOffset: pos &+ 16 &+ anchor2Offset, as: SIMD16<UInt8>.self)
            let a2 = rawHay.loadUnaligned(fromByteOffset: pos &+ 32 &+ anchor2Offset, as: SIMD16<UInt8>.self)
            let a3 = rawHay.loadUnaligned(fromByteOffset: pos &+ 48 &+ anchor2Offset, as: SIMD16<UInt8>.self)

            let m0 = ((v0 | vfMask) .== vf) .& ((a0 | va2Mask) .== va2)
            let m1 = ((v1 | vfMask) .== vf) .& ((a1 | va2Mask) .== va2)
            let m2 = ((v2 | vfMask) .== vf) .& ((a2 | va2Mask) .== va2)
            let m3 = ((v3 | vfMask) .== vf) .& ((a3 | va2Mask) .== va2)
            validatedEnd = pos &+ 64

            if any((m0 .| m1) .| (m2 .| m3)) {
                if any(m0) && checkMatchMaskCandidates(hay: hay, basePos: pos, matchMask: m0, needle: needle, needleLen: needleLen) {
                    found = true; break
                }
                if any(m1) && checkMatchMaskCandidates(hay: hay, basePos: pos &+ 16, matchMask: m1, needle: needle, needleLen: needleLen) {
                    found = true; break
                }
                if any(m2) && checkMatchMaskCandidates(hay: hay, basePos: pos &+ 32, matchMask: m2, needle: needle, needleLen: needleLen) {
                    found = true; break
                }
                if any(m3) && checkMatchMaskCandidates(hay: hay, basePos: pos &+ 48, matchMask: m3, needle: needle, needleLen: needleLen) {
                    found = true; break
                }
            }
            pos &+= 64
        }

        if !found {
            while pos + 16 <= scanLimit {
                let v = rawHay.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self)
                validAcc .&= (v &- v20) .<= v5e
                let a = rawHay.loadUnaligned(fromByteOffset: pos &+ anchor2Offset, as: SIMD16<UInt8>.self)
                let m = ((v | vfMask) .== vf) .& ((a | va2Mask) .== va2)
                validatedEnd = pos &+ 16
                if any(m) && checkMatchMaskCandidates(hay: hay, basePos: pos, matchMask: m, needle: needle, needleLen: needleLen) {
                    found = true
                    break
                }
                pos &+= 16
            }
        }

        if !found && pos < scanLimit {
            let tailPos = scanLimit &- 16
            let v = rawHay.loadUnaligned(fromByteOffset: tailPos, as: SIMD16<UInt8>.self)
            validAcc .&= (v &- v20) .<= v5e
            validatedEnd = scanLimit
            let a = rawHay.loadUnaligned(fromByteOffset: tailPos &+ anchor2Offset, as: SIMD16<UInt8>.self)
            let m = ((v | vfMask) .== vf) .& ((a | va2Mask) .== va2)
            if any(m) && checkMatchMaskCandidates(hay: hay, basePos: tailPos, matchMask: m, needle: needle, needleLen: needleLen) {
                found = true
            }
        }

        // Fast overlapping 16B suffix printable check when remaining unvalidated tail is <= 16B.
        if validatedEnd < hayLen && (hayLen &- validatedEnd) <= 16 && hayLen >= 16 {
            let vTail = rawHay.loadUnaligned(fromByteOffset: hayLen &- 16, as: SIMD16<UInt8>.self)
            validAcc .&= (vTail &- v20) .<= v5e
            validatedEnd = hayLen
        }

        // Check full suffix even after an early match (trailing combining marks / CRLF -> nil).
        if !all(validAcc) {
            if !validateByteSearchASCII(hay, count: hayLen) { return nil }
        } else if validatedEnd < hayLen {
            if !validateByteSearchASCII(hay + validatedEnd, count: hayLen &- validatedEnd) { return nil }
        }
        return found
    }

    nonisolated private static func asciiContains(_ needle: ExactASCIINeedle, in text: String) -> Bool? {
        needle.bytes.withUnsafeBufferPointer { nBuf in
            guard let nBase = nBuf.baseAddress else { return nil }
            let runHay: (UnsafeBufferPointer<UInt8>) -> Bool? = { hayBuf in
                guard let hBase = hayBuf.baseAddress else { return false }
                #if DECK_NEON_KERNELS
                let rc = deck_exact_ascii_contains_prepared_neon(hBase, hayBuf.count, nBase, nBuf.count)
                return rc < 0 ? nil : (rc != 0)
                #else
                return asciiContainsBuffer(
                    needle: nBase,
                    needleLen: nBuf.count,
                    anchor2Offset: needle.anchor2Offset,
                    first: needle.first,
                    firstMask: needle.firstMask,
                    anchor2: needle.anchor2,
                    anchor2Mask: needle.anchor2Mask,
                    hay: hBase,
                    hayLen: hayBuf.count
                )
                #endif
            }
            if let fast = text.utf8.withContiguousStorageIfAvailable(runHay) {
                return fast
            }
            var copy = text
            return copy.withUTF8(runHay)
        }
    }

    nonisolated private static func containsExactPrepared(
        _ needle: ExactASCIINeedle,
        in text: String,
        query: String,
        options: NSString.CompareOptions
    ) -> Bool {
        asciiContains(needle, in: text) ?? containsExactQuery(query, in: text, options: options)
    }

    nonisolated static func containsExactQueryFallback(_ query: String, in text: String) -> Bool {
        containsExactQuery(query, in: text, options: [.caseInsensitive, .diacriticInsensitive])
    }

    nonisolated private static func containsExactQuery(
        _ query: String, in text: String, options: NSString.CompareOptions
    ) -> Bool {
        guard !text.isEmpty else { return false }
        return (text as NSString).range(of: query, options: options).location != NSNotFound
    }

    nonisolated var fuzzyThreshold: Double { fuse.threshold }

    nonisolated func prepareFuzzyPattern(_ query: String) -> FuseSearch.Pattern {
        FuseSearch.Pattern(lowercased: fuse.prepareLowercasedText(query))
    }

    nonisolated func scoreFuzzyLowercased(_ pattern: FuseSearch.Pattern, in rawText: String) -> Double? {
        rawText.isEmpty ? nil : fuse.scoreLowercased(pattern, in: fuse.prepareLowercasedText(rawText))
    }

    // MARK: - Fuzzy Search

    @MainActor
    private func fuzzySearch(query: String, within items: [ClipboardItem]) -> [SearchMatch] {
        var results: [SearchMatch] = []
        results.reserveCapacity(min(items.count, 64))
        let pattern = FuseSearch.Pattern(lowercased: query.lowercased())

        for item in items {
            if Task.isCancelled { return [] }
            let searchText = item.searchableText
            let nsKey = Self.preparedTextCacheKey(item.uniqueId, namespace: "item")
            let lowercased: String
            if let cached = preparedLowercasedTextCache.object(forKey: nsKey) {
                lowercased = cached.text
            } else {
                let prepared = fuse.prepareLowercasedText(searchText)
                preparedLowercasedTextCache.setObject(
                    PreparedTextBox(prepared),
                    forKey: nsKey,
                    cost: prepared.utf8.count
                )
                lowercased = prepared
            }

            guard let result = fuse.searchLowercased(
                pattern,
                in: lowercased
            ) else {
                continue
            }

            // Convert Int ranges to String.Index ranges without forcing `count` on long strings.
            let stringRanges: [Range<String.Index>] = result.ranges.compactMap { intRange in
                guard let startIndex = searchText.index(
                    searchText.startIndex,
                    offsetBy: intRange.lowerBound,
                    limitedBy: searchText.endIndex
                ),
                let endIndex = searchText.index(
                    searchText.startIndex,
                    offsetBy: intRange.upperBound,
                    limitedBy: searchText.endIndex
                ) else {
                    return nil
                }
                return startIndex..<endIndex
            }

            results.append(SearchMatch(item: item, score: result.score, matchRanges: stringRanges))
        }

        if Task.isCancelled { return [] }

        // Sort by score (lower is better), then recency for equal-scored hits.
        return results.sorted { lhs, rhs in
            Self.isBetterScore(lhs.score, than: rhs.score) ?? Self.isMoreRecent(lhs.item, than: rhs.item)
        }
    }

    @inline(__always)
    nonisolated private func scoreFieldRawOrCached(
        _ pattern: FuseSearch.Pattern, rawText: String, bestScore: Double?,
        cacheKey: String?, cachePreparedText: Bool
    ) -> Double? {
        guard !rawText.isEmpty else { return nil }
        switch fuse.scoreRawASCII(pattern, in: rawText, thresholdOverride: bestScore) {
        case .match(let score): return score
        case .noMatch: return nil
        case .needsUnicodeFallback: break
        }
        let lowerText: String
        if let cacheKey {
            let nsKey = Self.preparedTextCacheKey(cacheKey, namespace: "snapshot")
            if let cached = preparedLowercasedTextCache.object(forKey: nsKey) {
                lowerText = cached.text
            } else {
                let prepared = fuse.prepareLowercasedText(rawText)
                if cachePreparedText {
                    preparedLowercasedTextCache.setObject(PreparedTextBox(prepared), forKey: nsKey, cost: prepared.utf8.count)
                }
                lowerText = prepared
            }
        } else {
            lowerText = fuse.prepareLowercasedText(rawText)
        }
        return fuse.scoreLowercased(pattern, in: lowerText)
    }

    nonisolated private func fuzzySearchIds(
        query: String,
        within snapshots: [SearchSnapshot],
        cachePreparedText: Bool
    ) -> [String] {
        var results: [(snapshot: SearchSnapshot, score: Double)] = []
        results.reserveCapacity(min(snapshots.count, 64))
        let pattern = FuseSearch.Pattern(lowercased: fuse.prepareLowercasedText(query))

        for snapshot in snapshots {
            if Task.isCancelled { return [] }
            var bestScore = scoreFieldRawOrCached(
                pattern, rawText: snapshot.title, bestScore: nil, cacheKey: nil, cachePreparedText: false
            )
            // Score 0 is an exact substring. No other field can sort ahead of it.
            if bestScore != 0,
               let score = scoreFieldRawOrCached(
                pattern, rawText: snapshot.appName, bestScore: bestScore, cacheKey: nil, cachePreparedText: false
               ) {
                bestScore = min(bestScore ?? score, score)
            }
            if bestScore != 0,
               let score = scoreFieldRawOrCached(
                pattern, rawText: snapshot.text, bestScore: bestScore,
                cacheKey: snapshot.uniqueId, cachePreparedText: cachePreparedText
               ) {
                bestScore = min(bestScore ?? score, score)
            }
            guard let score = bestScore else { continue }
            results.append((snapshot, score))
        }

        if Task.isCancelled { return [] }

        results.sort { lhs, rhs in
            Self.isBetterScore(lhs.score, than: rhs.score) ?? Self.isMoreRecent(lhs.snapshot, than: rhs.snapshot)
        }
        return results.map { $0.snapshot.uniqueId }
    }

    nonisolated private static func isBetterScore(_ lhs: Double?, than rhs: Double?) -> Bool? {
        let lhsScore = lhs.map { $0.isNaN ? 1.0 : $0 } ?? 1.0
        let rhsScore = rhs.map { $0.isNaN ? 1.0 : $0 } ?? 1.0
        if lhsScore < rhsScore { return true }
        if lhsScore > rhsScore { return false }
        return nil
    }

    @MainActor
    private static func isMoreRecent(_ lhs: ClipboardItem, than rhs: ClipboardItem) -> Bool {
        if lhs.timestamp != rhs.timestamp {
            return lhs.timestamp > rhs.timestamp
        }
        return (lhs.id ?? Int64.min) > (rhs.id ?? Int64.min)
    }

    nonisolated private static func isMoreRecent(_ lhs: SearchSnapshot, than rhs: SearchSnapshot) -> Bool {
        if lhs.timestamp != rhs.timestamp {
            return lhs.timestamp > rhs.timestamp
        }
        return lhs.rowId > rhs.rowId
    }

    // MARK: - Regex Search

    @MainActor
    private func regexSearch(query: String, within items: [ClipboardItem]) -> [SearchMatch] {
        // Validate regex
        guard let regex = RegexCache.shared.regex(for: query) else {
            return []
        }

        var results: [SearchMatch] = []
        results.reserveCapacity(min(items.count, 64))

        for item in items {
            if Task.isCancelled { return [] }
            let searchText = item.searchableText
            let nsRange = NSRange(searchText.startIndex..., in: searchText)

            if let match = regex.firstMatch(in: searchText, options: [], range: nsRange),
               let range = Range(match.range, in: searchText) {
                results.append(SearchMatch(item: item, score: 0, matchRanges: [range]))
            }
        }

        return results
    }

    nonisolated private func regexSearchIds(query: String, within snapshots: [SearchSnapshot]) -> [String] {
        guard let regex = RegexCache.shared.regex(for: query) else {
            return []
        }

        var results: [String] = []
        results.reserveCapacity(min(snapshots.count, 64))

        for snapshot in snapshots {
            if Task.isCancelled { return [] }
            if regex.firstMatch(
                in: snapshot.title,
                options: [],
                range: NSRange(snapshot.title.startIndex..., in: snapshot.title)
            ) != nil
                || regex.firstMatch(
                    in: snapshot.appName,
                    options: [],
                    range: NSRange(snapshot.appName.startIndex..., in: snapshot.appName)
                ) != nil
                || regex.firstMatch(
                    in: snapshot.text,
                    options: [],
                    range: NSRange(snapshot.text.startIndex..., in: snapshot.text)
                ) != nil {
                results.append(snapshot.uniqueId)
            }
        }

        return results
    }

    // MARK: - Mixed Search

    /// Mixed search: tries exact → regex → fuzzy in order
    @MainActor
    private func mixedSearch(query: String, within items: [ClipboardItem]) -> [SearchMatch] {
        // 1. Try exact match first
        var results = exactSearch(query: query, within: items)
        if Task.isCancelled { return [] }
        if !results.isEmpty {
            return results
        }

        // 2. Try regex if query looks like a regex pattern
        if looksLikeRegex(query) {
            results = regexSearch(query: query, within: items)
            if Task.isCancelled { return [] }
            if !results.isEmpty {
                return results
            }
        }

        // 3. Fall back to fuzzy search
        results = fuzzySearch(query: query, within: items)
        return results
    }

    nonisolated private func mixedSearchIds(
        query: String,
        within snapshots: [SearchSnapshot],
        cachePreparedText: Bool
    ) -> [String] {
        var results = exactSearchIds(query: query, within: snapshots)
        if Task.isCancelled { return [] }
        if !results.isEmpty {
            return results
        }

        if looksLikeRegex(query) {
            results = regexSearchIds(query: query, within: snapshots)
            if Task.isCancelled { return [] }
            if !results.isEmpty {
                return results
            }
        }

        results = fuzzySearchIds(query: query, within: snapshots, cachePreparedText: cachePreparedText)
        return results
    }

    /// Check if query looks like a regex pattern
    nonisolated static func looksLikeRegexQuery(_ query: String) -> Bool {
        // Check for common regex metacharacters
        let regexIndicators: [Character] = ["*", "+", "?", "^", "$", "[", "]", "(", ")", "{", "}", "|", "\\", "."]
        return query.contains(where: { regexIndicators.contains($0) })
    }

    nonisolated private func looksLikeRegex(_ query: String) -> Bool {
        Self.looksLikeRegexQuery(query)
    }
}
