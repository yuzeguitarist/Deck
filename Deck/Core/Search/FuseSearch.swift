// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
/// A Swift implementation of fuzzy string matching algorithm
/// Based on the Bitap algorithm with modifications for better fuzzy matching
final class FuseSearch {
    /// Threshold for fuzzy matching (0.0 = exact, 1.0 = match anything)
    /// Lower values require closer matches
    let threshold: Double

    /// Patterns this short can use the native byte search on longer text.
    private let maxPatternLength = 32

    nonisolated init(threshold: Double = 0.6) {
        self.threshold = threshold
    }

    struct FuseResult {
        let score: Double
        let ranges: [Range<Int>]
    }

    nonisolated func search(_ pattern: String, in text: String) -> FuseResult? {
        guard !pattern.isEmpty, !text.isEmpty else { return nil }

        let prepared = Pattern(lowercased: pattern.lowercased())
        let searchText = prepareLowercasedText(text)

        return searchLowercased(prepared, in: searchText)
    }

    /// Lowercase the full text. Truncating would change which rows match.
    /// Uses a 64B ARM64 NEON ASCII fast path (zero allocation when already lowercase ASCII).
    nonisolated func prepareLowercasedText(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        #if DECK_NEON_KERNELS
        let fastC: String? = text.utf8.withContiguousStorageIfAvailable { bytes -> String? in
            guard let base = bytes.baseAddress else { return text }
            let count = bytes.count
            if count > 0 && base[0] >= 0x80 { return nil }
            var ok: Int32 = 0
            let lowered = String(unsafeUninitializedCapacity: count) { out in
                guard let dst = out.baseAddress else { return 0 }
                ok = deck_ascii_lowercase_neon(base, count, dst)
                return ok != 0 ? count : 0
            }
            return ok != 0 ? lowered : nil
        } ?? nil
        return fastC ?? text.lowercased()
        #else
        let fastResult: String? = text.utf8.withContiguousStorageIfAvailable { bytes -> String? in
            guard let base = bytes.baseAddress else { return text }
            let count = bytes.count
            let raw = UnsafeRawPointer(base)
            let vA = SIMD16<UInt8>(repeating: 65)
            let v25 = SIMD16<UInt8>(repeating: 25)
            let v20 = SIMD16<UInt8>(repeating: 0x20)

            var i = 0
            var orAcc = SIMD16<UInt8>(repeating: 0)
            var hasUpper = false

            while i + 64 <= count {
                let v0 = raw.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                let v1 = raw.loadUnaligned(fromByteOffset: i &+ 16, as: SIMD16<UInt8>.self)
                let v2 = raw.loadUnaligned(fromByteOffset: i &+ 32, as: SIMD16<UInt8>.self)
                let v3 = raw.loadUnaligned(fromByteOffset: i &+ 48, as: SIMD16<UInt8>.self)
                orAcc |= (v0 | v1) | (v2 | v3)
                if !hasUpper {
                    let u01 = ((v0 &- vA) .<= v25) .| ((v1 &- vA) .<= v25)
                    let u23 = ((v2 &- vA) .<= v25) .| ((v3 &- vA) .<= v25)
                    if any(u01 .| u23) { hasUpper = true }
                }
                i &+= 64
            }
            while i + 16 <= count {
                let v = raw.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                orAcc |= v
                if !hasUpper && any((v &- vA) .<= v25) { hasUpper = true }
                i &+= 16
            }
            var tailOr: UInt8 = 0
            while i < count {
                let b = base[i]
                tailOr |= b
                if (b &- 65) <= 25 { hasUpper = true }
                i &+= 1
            }
            if ((orAcc.max() | tailOr) & 0x80) != 0 {
                return nil
            }
            if !hasUpper {
                return text
            }
            return String(unsafeUninitializedCapacity: count) { out in
                guard let dst = out.baseAddress else { return 0 }
                let rawDst = UnsafeMutableRawPointer(dst)
                var j = 0
                while j + 64 <= count {
                    let v0 = raw.loadUnaligned(fromByteOffset: j, as: SIMD16<UInt8>.self)
                    let v1 = raw.loadUnaligned(fromByteOffset: j &+ 16, as: SIMD16<UInt8>.self)
                    let v2 = raw.loadUnaligned(fromByteOffset: j &+ 32, as: SIMD16<UInt8>.self)
                    let v3 = raw.loadUnaligned(fromByteOffset: j &+ 48, as: SIMD16<UInt8>.self)
                    rawDst.storeBytes(of: v0.replacing(with: v0 | v20, where: (v0 &- vA) .<= v25), toByteOffset: j, as: SIMD16<UInt8>.self)
                    rawDst.storeBytes(of: v1.replacing(with: v1 | v20, where: (v1 &- vA) .<= v25), toByteOffset: j &+ 16, as: SIMD16<UInt8>.self)
                    rawDst.storeBytes(of: v2.replacing(with: v2 | v20, where: (v2 &- vA) .<= v25), toByteOffset: j &+ 32, as: SIMD16<UInt8>.self)
                    rawDst.storeBytes(of: v3.replacing(with: v3 | v20, where: (v3 &- vA) .<= v25), toByteOffset: j &+ 48, as: SIMD16<UInt8>.self)
                    j &+= 64
                }
                while j + 16 <= count {
                    let v = raw.loadUnaligned(fromByteOffset: j, as: SIMD16<UInt8>.self)
                    rawDst.storeBytes(of: v.replacing(with: v | v20, where: (v &- vA) .<= v25), toByteOffset: j, as: SIMD16<UInt8>.self)
                    j &+= 16
                }
                while j < count {
                    let b = base[j]
                    dst[j] = (b &- 65) <= 25 ? (b | 0x20) : b
                    j &+= 1
                }
                return count
            }
        } ?? nil
        return fastResult ?? text.lowercased()
        #endif
    }

    nonisolated struct Pattern: Sendable {
        let lowercased: String
        let characters: [Character]
        let ascii: [UInt8]?
        /// UTF-8 of each scalar when every scalar is "simple" (see `isSimpleScalar`).
        let simpleScalars: [[UInt8]]?
        let utf8: [UInt8]

        init(lowercased: String) {
            self.lowercased = lowercased
            characters = Array(lowercased)
            utf8 = Array(lowercased.utf8)
            ascii = lowercased.utf8.allSatisfy(FuseSearch.isByteSearchCharacter) ? utf8 : nil
            simpleScalars = lowercased.unicodeScalars.allSatisfy { FuseSearch.isSimpleScalar($0.value) }
                ? lowercased.unicodeScalars.map { Array(String($0).utf8) }
                : nil
        }
    }

    /// Scalars that always form a Character on their own and have no canonically
    /// equivalent counterpart in this set, so for text made only of them Character
    /// equality is scalar equality and grapheme indices are scalar indices. Excludes
    /// combining marks, joiners, variation selectors, CR (CR LF is one Character),
    /// Hangul, and singletons such as U+212B ANGSTROM SIGN. FuseSearchTests checks
    /// these properties for every scalar in the set.
    nonisolated static func isSimpleScalar(_ value: UInt32) -> Bool {
        switch value {
        case 0x09, 0x0A, 0x20...0x7E,
             0xA0...0xFF,
             0x2010...0x2027, 0x2030...0x205E,
             0x3000...0x3029, 0x3030...0x303F,
             0x3041...0x3096, 0x309B...0x30FF,
             0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xFF01...0xFF5E:
            return true
        default:
            return false
        }
    }

    @inline(__always)
    private nonisolated static func simdIsByteSearch(_ v: SIMD16<UInt8>) -> SIMDMask<SIMD16<Int8>> {
        ((v &- SIMD16<UInt8>(repeating: 0x20)) .<= SIMD16<UInt8>(repeating: 0x5E))
            .| ((v &- SIMD16<UInt8>(repeating: 0x09)) .<= SIMD16<UInt8>(repeating: 0x01))
    }

    @inline(__always)
    private nonisolated static func firstMatchedLane(_ mask: SIMDMask<SIMD16<Int8>>) -> Int {
        #if _endian(little)
        let bits = unsafeBitCast(mask, to: SIMD2<UInt64>.self)
        if bits[0] != 0 {
            return bits[0].trailingZeroBitCount >> 3
        }
        return 8 &+ (bits[1].trailingZeroBitCount >> 3)
        #else
        for lane in 0..<16 where mask[lane] { return lane }
        return 0
        #endif
    }

    @inline(__always)
    private nonisolated static func findByteNEON(_ base: UnsafePointer<UInt8>, count: Int, target: UInt8) -> Int {
        if count == 0 { return -1 }
        if count < 16 {
            var i = 0
            while i < count {
                if base[i] == target { return i }
                i &+= 1
            }
            return -1
        }
        let raw = UnsafeRawPointer(base)
        let vt = SIMD16<UInt8>(repeating: target)
        var pos = 0
        while pos + 64 <= count {
            let m0 = raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self) .== vt
            let m1 = raw.loadUnaligned(fromByteOffset: pos &+ 16, as: SIMD16<UInt8>.self) .== vt
            let m2 = raw.loadUnaligned(fromByteOffset: pos &+ 32, as: SIMD16<UInt8>.self) .== vt
            let m3 = raw.loadUnaligned(fromByteOffset: pos &+ 48, as: SIMD16<UInt8>.self) .== vt
            if any((m0 .| m1) .| (m2 .| m3)) {
                if any(m0) { return pos &+ firstMatchedLane(m0) }
                if any(m1) { return pos &+ 16 &+ firstMatchedLane(m1) }
                if any(m2) { return pos &+ 32 &+ firstMatchedLane(m2) }
                return pos &+ 48 &+ firstMatchedLane(m3)
            }
            pos &+= 64
        }
        while pos + 16 <= count {
            let m = raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self) .== vt
            if any(m) { return pos &+ firstMatchedLane(m) }
            pos &+= 16
        }
        if pos < count {
            let tail = count &- 16
            let m = raw.loadUnaligned(fromByteOffset: tail, as: SIMD16<UInt8>.self) .== vt
            if any(m) { return tail &+ firstMatchedLane(m) }
        }
        return -1
    }

    @inline(__always)
    private nonisolated static func checkExactMask(
        hay: UnsafePointer<UInt8>,
        basePos: Int,
        mask: SIMDMask<SIMD16<Int8>>,
        needle: UnsafePointer<UInt8>,
        needleLen: Int
    ) -> Int {
        #if _endian(little)
        let bits = unsafeBitCast(mask, to: SIMD2<UInt64>.self)
        var lo = bits[0]
        while lo != 0 {
            let lane = lo.trailingZeroBitCount >> 3
            let cand = basePos &+ lane
            if needleLen == 2 || memcmp(hay + (cand &+ 1), needle + 1, needleLen &- 1) == 0 {
                return cand
            }
            lo &= ~(UInt64(0xFF) << (lane << 3))
        }
        var hi = bits[1]
        while hi != 0 {
            let lane = 8 &+ (hi.trailingZeroBitCount >> 3)
            let cand = basePos &+ lane
            if needleLen == 2 || memcmp(hay + (cand &+ 1), needle + 1, needleLen &- 1) == 0 {
                return cand
            }
            hi &= ~(UInt64(0xFF) << ((lane &- 8) << 3))
        }
        return -1
        #else
        for lane in 0..<16 where mask[lane] {
            let cand = basePos &+ lane
            if needleLen == 2 || memcmp(hay + (cand &+ 1), needle + 1, needleLen &- 1) == 0 {
                return cand
            }
        }
        return -1
        #endif
    }

    @inline(__always)
    private nonisolated static func findExactNEON(
        hay: UnsafePointer<UInt8>,
        hayLen: Int,
        needle: UnsafePointer<UInt8>,
        needleLen: Int
    ) -> Int {
        if needleLen == 0 || hayLen < needleLen { return -1 }
        let first = needle[0]
        if needleLen == 1 {
            return findByteNEON(hay, count: hayLen, target: first)
        }
        var anchor2Off = needleLen &- 1
        var anchor2 = needle[anchor2Off]
        if anchor2 == first && needleLen > 2 {
            var k = needleLen &- 2
            while k >= 1 {
                if needle[k] != first {
                    anchor2Off = k
                    anchor2 = needle[k]
                    break
                }
                k &-= 1
            }
        }
        let scanLimit = hayLen &- needleLen &+ 1
        if scanLimit < 16 {
            var pos = 0
            while pos < scanLimit {
                if hay[pos] == first && hay[pos &+ anchor2Off] == anchor2 &&
                    (needleLen == 2 || memcmp(hay + (pos &+ 1), needle + 1, needleLen &- 1) == 0) {
                    return pos
                }
                pos &+= 1
            }
            return -1
        }
        let raw = UnsafeRawPointer(hay)
        let vf = SIMD16<UInt8>(repeating: first)
        let va2 = SIMD16<UInt8>(repeating: anchor2)
        var pos = 0
        while pos + 64 <= scanLimit {
            let m0 = (raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self) .== vf)
                .& (raw.loadUnaligned(fromByteOffset: pos &+ anchor2Off, as: SIMD16<UInt8>.self) .== va2)
            let m1 = (raw.loadUnaligned(fromByteOffset: pos &+ 16, as: SIMD16<UInt8>.self) .== vf)
                .& (raw.loadUnaligned(fromByteOffset: pos &+ 16 &+ anchor2Off, as: SIMD16<UInt8>.self) .== va2)
            let m2 = (raw.loadUnaligned(fromByteOffset: pos &+ 32, as: SIMD16<UInt8>.self) .== vf)
                .& (raw.loadUnaligned(fromByteOffset: pos &+ 32 &+ anchor2Off, as: SIMD16<UInt8>.self) .== va2)
            let m3 = (raw.loadUnaligned(fromByteOffset: pos &+ 48, as: SIMD16<UInt8>.self) .== vf)
                .& (raw.loadUnaligned(fromByteOffset: pos &+ 48 &+ anchor2Off, as: SIMD16<UInt8>.self) .== va2)
            if any((m0 .| m1) .| (m2 .| m3)) {
                if any(m0) {
                    let hit = checkExactMask(hay: hay, basePos: pos, mask: m0, needle: needle, needleLen: needleLen)
                    if hit >= 0 { return hit }
                }
                if any(m1) {
                    let hit = checkExactMask(hay: hay, basePos: pos &+ 16, mask: m1, needle: needle, needleLen: needleLen)
                    if hit >= 0 { return hit }
                }
                if any(m2) {
                    let hit = checkExactMask(hay: hay, basePos: pos &+ 32, mask: m2, needle: needle, needleLen: needleLen)
                    if hit >= 0 { return hit }
                }
                if any(m3) {
                    let hit = checkExactMask(hay: hay, basePos: pos &+ 48, mask: m3, needle: needle, needleLen: needleLen)
                    if hit >= 0 { return hit }
                }
            }
            pos &+= 64
        }
        while pos + 16 <= scanLimit {
            let m = (raw.loadUnaligned(fromByteOffset: pos, as: SIMD16<UInt8>.self) .== vf)
                .& (raw.loadUnaligned(fromByteOffset: pos &+ anchor2Off, as: SIMD16<UInt8>.self) .== va2)
            if any(m) {
                let hit = checkExactMask(hay: hay, basePos: pos, mask: m, needle: needle, needleLen: needleLen)
                if hit >= 0 { return hit }
            }
            pos &+= 16
        }
        if pos < scanLimit {
            let tail = scanLimit &- 16
            let m = (raw.loadUnaligned(fromByteOffset: tail, as: SIMD16<UInt8>.self) .== vf)
                .& (raw.loadUnaligned(fromByteOffset: tail &+ anchor2Off, as: SIMD16<UInt8>.self) .== va2)
            if any(m) {
                let hit = checkExactMask(hay: hay, basePos: tail, mask: m, needle: needle, needleLen: needleLen)
                if hit >= 0 { return hit }
            }
        }
        return -1
    }

    /// Fused 64B NEON classify + optional first-byte anchor scan.
    /// On the common pure-ASCII path, locates the first occurrence of `firstASCII`
    /// while validating the text in a SINGLE pass over memory.
    private nonisolated static func classifySimpleTextFused(
        _ bytes: UnsafeBufferPointer<UInt8>,
        firstASCII: UInt8?
    ) -> (isSimple: Bool, isASCII: Bool, scalarCount: Int, firstMatchPos: Int) {
        guard let base = bytes.baseAddress else { return (true, true, 0, -1) }
        let count = bytes.count
        let raw = UnsafeRawPointer(base)
        var index = 0
        var firstPos = -1

        if let target = firstASCII {
            let vt = SIMD16<UInt8>(repeating: target)
            while index + 64 <= count {
                let v0 = raw.loadUnaligned(fromByteOffset: index, as: SIMD16<UInt8>.self)
                let v1 = raw.loadUnaligned(fromByteOffset: index &+ 16, as: SIMD16<UInt8>.self)
                let v2 = raw.loadUnaligned(fromByteOffset: index &+ 32, as: SIMD16<UInt8>.self)
                let v3 = raw.loadUnaligned(fromByteOffset: index &+ 48, as: SIMD16<UInt8>.self)
                let ok0 = simdIsByteSearch(v0)
                let ok1 = simdIsByteSearch(v1)
                let ok2 = simdIsByteSearch(v2)
                let ok3 = simdIsByteSearch(v3)
                if !all((ok0 .& ok1) .& (ok2 .& ok3)) { break }
                if firstPos < 0 {
                    let m0 = v0 .== vt
                    let m1 = v1 .== vt
                    let m2 = v2 .== vt
                    let m3 = v3 .== vt
                    if any((m0 .| m1) .| (m2 .| m3)) {
                        if any(m0) { firstPos = index &+ firstMatchedLane(m0) }
                        else if any(m1) { firstPos = index &+ 16 &+ firstMatchedLane(m1) }
                        else if any(m2) { firstPos = index &+ 32 &+ firstMatchedLane(m2) }
                        else { firstPos = index &+ 48 &+ firstMatchedLane(m3) }
                    }
                }
                index &+= 64
            }
            while index + 16 <= count {
                let v = raw.loadUnaligned(fromByteOffset: index, as: SIMD16<UInt8>.self)
                if !all(simdIsByteSearch(v)) { break }
                if firstPos < 0 {
                    let m = v .== vt
                    if any(m) { firstPos = index &+ firstMatchedLane(m) }
                }
                index &+= 16
            }
        } else {
            while index + 64 <= count {
                let ok0 = simdIsByteSearch(raw.loadUnaligned(fromByteOffset: index, as: SIMD16<UInt8>.self))
                let ok1 = simdIsByteSearch(raw.loadUnaligned(fromByteOffset: index &+ 16, as: SIMD16<UInt8>.self))
                let ok2 = simdIsByteSearch(raw.loadUnaligned(fromByteOffset: index &+ 32, as: SIMD16<UInt8>.self))
                let ok3 = simdIsByteSearch(raw.loadUnaligned(fromByteOffset: index &+ 48, as: SIMD16<UInt8>.self))
                if !all((ok0 .& ok1) .& (ok2 .& ok3)) { break }
                index &+= 64
            }
            while index + 16 <= count {
                if !all(simdIsByteSearch(raw.loadUnaligned(fromByteOffset: index, as: SIMD16<UInt8>.self))) { break }
                index &+= 16
            }
        }

        var scalars = index
        var isASCII = true
        while index < count {
            let lead = base[index]
            if lead < 0x80 {
                // Re-enter 16B NEON only when sitting on an ASCII byte.
                if index + 16 <= count {
                    let chunk = raw.loadUnaligned(fromByteOffset: index, as: SIMD16<UInt8>.self)
                    if all(simdIsByteSearch(chunk)) {
                        if isASCII, firstPos < 0, let target = firstASCII {
                            let m = chunk .== SIMD16<UInt8>(repeating: target)
                            if any(m) { firstPos = index &+ firstMatchedLane(m) }
                        }
                        index &+= 16
                        scalars &+= 16
                        continue
                    }
                }
                guard isByteSearchCharacter(lead) else { return (false, false, 0, -1) }
                if isASCII, firstPos < 0, let target = firstASCII, lead == target {
                    firstPos = index
                }
                index &+= 1
            } else {
                isASCII = false
                let length: Int
                var value: UInt32
                switch lead {
                case 0xC2...0xDF: length = 2; value = UInt32(lead & 0x1F)
                case 0xE0...0xEF: length = 3; value = UInt32(lead & 0x0F)
                default: return (false, false, 0, -1)  // 4-byte scalars are never simple
                }
                guard index + length <= count else { return (false, false, 0, -1) }
                for offset in 1..<length {
                    value = (value << 6) | UInt32(base[index &+ offset] & 0x3F)
                }
                guard isSimpleScalar(value) else { return (false, false, 0, -1) }
                index &+= length
            }
            scalars &+= 1
        }
        return (true, isASCII, scalars, firstPos)
    }

    /// One pass over UTF-8: whether every scalar is simple, whether it is all
    /// byte-search ASCII (including `\t` and `\n`), and the scalar count.
    /// 64 bytes per step on the ASCII path.
    nonisolated static func classifySimpleText(_ bytes: UnsafeBufferPointer<UInt8>) -> (isSimple: Bool, isASCII: Bool, scalarCount: Int) {
        #if DECK_NEON_KERNELS
        guard let base = bytes.baseAddress else { return (true, true, 0) }
        var scalars = 0
        let kind = deck_fuse_classify_simple_neon(base, bytes.count, &scalars)
        if kind == 2 { return (true, true, scalars) }
        if kind == 1 { return (true, false, scalars) }
        return (false, false, 0)
        #else
        let res = classifySimpleTextFused(bytes, firstASCII: nil)
        return (res.isSimple, res.isASCII, res.scalarCount)
        #endif
    }

    /// 64B NEON UTF-8 scalar count: `(b & 0xC0) != 0x80 <=> Int8(bitPattern: b) >= -64`.
    /// Batches up to 60 iterations (max lane sum = 240 <= 255) before horizontal sum.
    nonisolated private static func scalarCount(_ base: UnsafePointer<UInt8>, from start: Int, to end: Int) -> Int {
        #if DECK_NEON_KERNELS
        guard end > start else { return 0 }
        return deck_utf8_scalar_count_neon(base + start, end &- start)
        #else
        var count = 0
        var index = start
        let raw = UnsafeRawPointer(base)
        if end &- index >= 16 {
            let neg64 = SIMD16<Int8>(repeating: -64)
            let zero = SIMD16<UInt8>(repeating: 0)
            let one = SIMD16<UInt8>(repeating: 1)

            while index + 64 <= end {
                let iters = min((end &- index) >> 6, 60)
                var acc = zero
                for _ in 0..<iters {
                    let s0 = raw.loadUnaligned(fromByteOffset: index, as: SIMD16<Int8>.self)
                    let s1 = raw.loadUnaligned(fromByteOffset: index &+ 16, as: SIMD16<Int8>.self)
                    let s2 = raw.loadUnaligned(fromByteOffset: index &+ 32, as: SIMD16<Int8>.self)
                    let s3 = raw.loadUnaligned(fromByteOffset: index &+ 48, as: SIMD16<Int8>.self)
                    acc &+= zero.replacing(with: one, where: s0 .>= neg64)
                    acc &+= zero.replacing(with: one, where: s1 .>= neg64)
                    acc &+= zero.replacing(with: one, where: s2 .>= neg64)
                    acc &+= zero.replacing(with: one, where: s3 .>= neg64)
                    index &+= 64
                }
                var sum = 0
                for lane in 0..<16 { sum &+= Int(acc[lane]) }
                count &+= sum
            }
            if index + 16 <= end {
                var acc = zero
                while index + 16 <= end {
                    let s = raw.loadUnaligned(fromByteOffset: index, as: SIMD16<Int8>.self)
                    acc &+= zero.replacing(with: one, where: s .>= neg64)
                    index &+= 16
                }
                var sum = 0
                for lane in 0..<16 { sum &+= Int(acc[lane]) }
                count &+= sum
            }
        }
        while index < end {
            if (base[index] & 0xC0) != 0x80 { count &+= 1 }
            index &+= 1
        }
        return count
        #endif
    }

    /// Computes a provably safe upper bound on the last matched index given the actual matched `first`
    /// index (`10*n*score = 2*n + 5*last - 2*first + 5 - 7*m`). Uses a +1.0 IEEE-754 safety margin
    /// and NaN-safe comparison so exact `score == threshold` hits (e.g. n=20, m=2, first=3, last=19)
    /// are never dropped and NaN thresholds cleanly return nil.
    @inline(__always)
    private nonisolated func safeMaxLastIndex(first: Int, patternCount: Int, textLength: Int) -> Int? {
        let denom = Double(max(1, textLength))
        let maxLastD = floor(((threshold - 0.2) * 2.0 * denom) + 0.4 * Double(first) + 1.4 * Double(patternCount) - 1.0) + 1.0
        guard maxLastD >= Double(first + patternCount - 1) else { return nil }
        if maxLastD >= Double(textLength - 1) {
            return textLength - 1
        }
        return Int(maxLastD)
    }

    /// Exact then greedy fuzzy match on simple text, in scalar (= Character) indices.
    /// Same results as `searchCharacters` for simple text, without grapheme iteration.
    @inline(never)
    nonisolated private func searchSimpleText(
        _ pattern: Pattern,
        scalars patternScalars: [[UInt8]],
        in bytes: UnsafeBufferPointer<UInt8>,
        textScalarCount: Int,
        includeRanges: Bool
    ) -> FuseResult? {
        guard let base = bytes.baseAddress else { return nil }
        let found = pattern.utf8.withUnsafeBufferPointer { needle -> UnsafeMutableRawPointer? in
            guard let needleBase = needle.baseAddress else { return nil }
            return memmem(base, bytes.count, needleBase, needle.count)
        }
        if let found {
            guard includeRanges else { return FuseResult(score: 0, ranges: []) }
            let byteOffset = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
            let start = Self.scalarCount(base, from: 0, to: byteOffset)
            return FuseResult(score: 0, ranges: [start..<(start + patternScalars.count)])
        }

        let patternCount = patternScalars.count
        var ranges: [Range<Int>] = []
        if includeRanges { ranges.reserveCapacity(min(patternCount, 6)) }
        var rStart = 0, rEnd = -2
        var byteOffset = 0, scalarOffset = 0
        var first = 0, last = 0
        var maxLastScalar = textScalarCount - 1

        for (k, scalar) in patternScalars.enumerated() {
            let hit: UnsafeMutableRawPointer?
            if scalar.count == 1 {
                hit = memchr(base + byteOffset, Int32(scalar[0]), bytes.count - byteOffset)
            } else {
                hit = scalar.withUnsafeBufferPointer { needle -> UnsafeMutableRawPointer? in
                    memmem(base + byteOffset, bytes.count - byteOffset, needle.baseAddress!, needle.count)
                }
            }
            guard let hit else { return nil }
            let position = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
            let index = scalarOffset + Self.scalarCount(base, from: byteOffset, to: position)
            if k == 0 {
                first = index
                guard let bound = safeMaxLastIndex(first: first, patternCount: patternCount, textLength: textScalarCount) else {
                    return nil
                }
                maxLastScalar = bound
                rStart = index; rEnd = index
            } else {
                let remainingAfter = patternCount - 1 - k
                if index + remainingAfter > maxLastScalar { return nil }
                if includeRanges {
                    if index == rEnd &+ 1 { rEnd = index }
                    else { ranges.append(rStart..<(rEnd &+ 1)); rStart = index; rEnd = index }
                }
            }
            last = index
            byteOffset = position + scalar.count
            scalarOffset = index + 1
        }
        let denom = Double(max(1, textScalarCount))
        let totalDistance = last - first + 1 - patternCount
        let consecutiveBonus = 1.0 - (Double(totalDistance) / denom)
        let startBonus = 1.0 - (Double(first) / denom)
        let coverageRatio = Double(patternCount) / denom
        let score = 1.0 - (consecutiveBonus * 0.5 + startBonus * 0.3 + coverageRatio * 0.2)
        guard score <= threshold else { return nil }
        if includeRanges { ranges.append(rStart..<(rEnd &+ 1)) }
        return FuseResult(score: score, ranges: ranges)
    }

    @inline(__always)
    nonisolated static func isByteSearchCharacter(_ byte: UInt8) -> Bool {
        (byte &- 0x20) <= 0x5E || byte == 0x09 || byte == 0x0A
    }

    #if canImport(Darwin) && DECK_NEON_KERNELS
    @inline(__always)
    private nonisolated static func materializeRanges(from pairs: UnsafePointer<Int32>, count rangeCount: Int) -> [Range<Int>] {
        @inline(__always)
        func r(_ i: Int) -> Range<Int> {
            Range(uncheckedBounds: (Int(pairs[i &* 2]), Int(pairs[i &* 2 &+ 1])))
        }
        switch rangeCount {
        case 1: return [r(0)]
        case 2: return [r(0), r(1)]
        case 3: return [r(0), r(1), r(2)]
        case 4: return [r(0), r(1), r(2), r(3)]
        case 5: return [r(0), r(1), r(2), r(3), r(4)]
        case 6: return [r(0), r(1), r(2), r(3), r(4), r(5)]
        default:
            return materializeRangesMany(from: pairs, count: rangeCount)
        }
    }

    @inline(never)
    private nonisolated static func materializeRangesMany(from pairs: UnsafePointer<Int32>, count rangeCount: Int) -> [Range<Int>] {
        Array(unsafeUninitializedCapacity: rangeCount) { buf, initializedCount in
            for i in 0..<rangeCount {
                buf[i] = Range(uncheckedBounds: (Int(pairs[i &* 2]), Int(pairs[i &* 2 &+ 1])))
            }
            initializedCount = rangeCount
        }
    }

    @inline(never)
    private nonisolated func searchLongASCIIRangesNEON(
        _ pattern: Pattern, scalars simpleScalars: [[UInt8]], in lowercasedText: String,
        bytes: UnsafeBufferPointer<UInt8>, base: UnsafePointer<UInt8>,
        needleBase: UnsafePointer<UInt8>, needleCount: Int
    ) -> FuseResult? {
        var out = DeckFuseMatchOutput()
        return withUnsafeTemporaryAllocation(of: Int32.self, capacity: needleCount &* 2) { pairBuf -> FuseResult? in
            guard let pairBase = pairBuf.baseAddress else { return nil }
            let rc = deck_fuse_search_ascii_ranges_neon(base, bytes.count, needleBase, needleCount, threshold, pairBase, &out)
            switch rc {
            case 4: let start = Int(out.exact_start); return FuseResult(score: 0, ranges: [Range(uncheckedBounds: (start, start &+ needleCount))])
            case 5: return FuseResult(score: out.score, ranges: Self.materializeRanges(from: pairBase, count: out.range_count))
            case 3: return nil
            case 1: return searchSimpleText(pattern, scalars: simpleScalars, in: bytes, textScalarCount: out.scalar_count, includeRanges: true)
            default: return searchCharacters(pattern, in: lowercasedText, includeRanges: true)
            }
        }
    }

    @inline(never)
    private nonisolated func searchNonASCIIPatternNEON(
        _ pattern: Pattern, scalars simpleScalars: [[UInt8]], in lowercasedText: String,
        bytes: UnsafeBufferPointer<UInt8>, base: UnsafePointer<UInt8>, includeRanges: Bool
    ) -> FuseResult? {
        var out = DeckFuseMatchOutput()
        let rc = deck_fuse_search_ascii_ranges_neon(base, bytes.count, nil, 0, threshold, nil, &out)
        if rc == 3 { return nil }
        if rc == 1 { return searchSimpleText(pattern, scalars: simpleScalars, in: bytes, textScalarCount: out.scalar_count, includeRanges: includeRanges) }
        return searchCharacters(pattern, in: lowercasedText, includeRanges: includeRanges)
    }
    #endif

    /// Search using pre-lowercased inputs and the query prepared once across all rows.
    nonisolated func searchLowercased(_ pattern: Pattern, in lowercasedText: String, includeRanges: Bool = true) -> FuseResult? {
        guard !pattern.lowercased.isEmpty, !lowercasedText.isEmpty else { return nil }

        #if canImport(Darwin)
        if let simpleScalars = pattern.simpleScalars,
           let result = lowercasedText.utf8.withContiguousStorageIfAvailable({ bytes -> FuseResult? in
               #if DECK_NEON_KERNELS
               guard let base = bytes.baseAddress else { return nil }
               guard let ascii = pattern.ascii else {
                   return searchNonASCIIPatternNEON(pattern, scalars: simpleScalars, in: lowercasedText, bytes: bytes, base: base, includeRanges: includeRanges)
               }
               return ascii.withUnsafeBufferPointer { needle -> FuseResult? in
                   guard let needleBase = needle.baseAddress else { return nil }
                   let needleCount = needle.count
                   if !includeRanges {
                       var textScalars = 0, score: Double = 0, exactStart: Int64 = -1
                       let rc = deck_fuse_search_ascii_or_classify_neon(
                           base, bytes.count, needleBase, needleCount, threshold, 0, nil, &score, &textScalars, &exactStart
                       )
                       switch rc {
                       case 4: return FuseResult(score: 0, ranges: [])
                       case 5: return FuseResult(score: score, ranges: [])
                       case 3: return nil
                       case 1: return searchSimpleText(pattern, scalars: simpleScalars, in: bytes, textScalarCount: textScalars, includeRanges: false)
                       default: return searchCharacters(pattern, in: lowercasedText, includeRanges: false)
                       }
                   }
                   if needleCount <= 16 {
                       var out = DeckFuseMatchOutput()
                       var stackPairs = SIMD32<Int32>()
                       let rc = withUnsafeMutableBytes(of: &stackPairs) { raw in
                           deck_fuse_search_ascii_ranges_neon(
                               base, bytes.count, needleBase, needleCount, threshold,
                               raw.baseAddress?.assumingMemoryBound(to: Int32.self), &out
                           )
                       }
                       switch rc {
                       case 4: let start = Int(out.exact_start); return FuseResult(score: 0, ranges: [Range(uncheckedBounds: (start, start &+ needleCount))])
                       case 5:
                           let ranges = withUnsafeBytes(of: &stackPairs) { raw in
                               Self.materializeRanges(from: raw.baseAddress!.assumingMemoryBound(to: Int32.self), count: out.range_count)
                           }
                           return FuseResult(score: out.score, ranges: ranges)
                       case 3: return nil
                       case 1: return searchSimpleText(pattern, scalars: simpleScalars, in: bytes, textScalarCount: out.scalar_count, includeRanges: true)
                       default: return searchCharacters(pattern, in: lowercasedText, includeRanges: true)
                       }
                   }
                   return searchLongASCIIRangesNEON(pattern, scalars: simpleScalars, in: lowercasedText, bytes: bytes, base: base, needleBase: needleBase, needleCount: needleCount)
               }
               #else
               // A combining mark beyond a byte hit can change its Unicode match, so
               // byte search is only used when every scalar is simple.
               let firstASCII = pattern.ascii?.first
               let shape = Self.classifySimpleTextFused(bytes, firstASCII: firstASCII)
               guard shape.isSimple else {
                   return searchCharacters(pattern, in: lowercasedText, includeRanges: includeRanges)
               }
               if shape.isASCII {
                   // Pure ASCII simple text can never match a pattern containing a non-ASCII simple scalar.
                   guard let ascii = pattern.ascii else { return nil }
                   // Fused scan already proved pattern[0] is absent from the entire ASCII haystack.
                   guard shape.firstMatchPos >= 0 else { return nil }
                   return ascii.withUnsafeBufferPointer { needle in
                       guard let base = bytes.baseAddress, let needleBase = needle.baseAddress else { return nil }
                       let firstPos = shape.firstMatchPos
                       let suffixLen = bytes.count &- firstPos
                       if suffixLen >= needle.count {
                           let exactRel = Self.findExactNEON(
                               hay: base + firstPos,
                               hayLen: suffixLen,
                               needle: needleBase,
                               needleLen: needle.count
                           )
                           if exactRel >= 0 {
                               guard includeRanges else { return FuseResult(score: 0, ranges: []) }
                               let start = firstPos &+ exactRel
                               return FuseResult(score: 0, ranges: [start..<(start &+ needle.count)])
                           }
                       }
                       return fuzzyMatchBytes(
                           needle,
                           base: base,
                           textLength: bytes.count,
                           firstMatchIndex: firstPos,
                           includeRanges: includeRanges
                       )
                   }
               }
               return searchSimpleText(
                   pattern,
                   scalars: simpleScalars,
                   in: bytes,
                   textScalarCount: shape.scalarCount,
                   includeRanges: includeRanges
               )
               #endif
           }) {
            return result
        }
        #endif

        return searchCharacters(pattern, in: lowercasedText, includeRanges: includeRanges)
    }

    @inline(never)
    nonisolated private func searchCharacters(
        _ pattern: Pattern, in lowercasedText: String, includeRanges: Bool
    ) -> FuseResult? {
        if let range = lowercasedText.range(of: pattern.lowercased) {
            guard includeRanges else { return FuseResult(score: 0.0, ranges: []) }
            let startIndex = lowercasedText.distance(from: lowercasedText.startIndex, to: range.lowerBound)
            let endIndex = lowercasedText.distance(from: lowercasedText.startIndex, to: range.upperBound)
            return FuseResult(score: 0.0, ranges: [startIndex..<endIndex])
        }
        return fuzzyMatch(pattern: pattern.characters, in: lowercasedText, includeRanges: includeRanges)
    }

    // MARK: - Private Methods

    #if canImport(Darwin)
    nonisolated private func fuzzyMatchBytes(
        _ pattern: UnsafeBufferPointer<UInt8>,
        base: UnsafePointer<UInt8>,
        textLength: Int,
        firstMatchIndex: Int,
        includeRanges: Bool
    ) -> FuseResult? {
        let patternCount = pattern.count
        guard patternCount > 0, firstMatchIndex + patternCount <= textLength else { return nil }

        // Tighten search window for remaining pattern bytes using the Lean-4-proved
        // maxLastIdx bound from actual `firstMatchIndex`.
        guard let maxLast = safeMaxLastIndex(first: firstMatchIndex, patternCount: patternCount, textLength: textLength) else {
            return nil
        }

        if !includeRanges {
            var offset = firstMatchIndex &+ 1
            for index in 1..<patternCount {
                let remainingAfter = patternCount &- 1 &- index
                let maxPos = maxLast &- remainingAfter
                guard offset <= maxPos else { return nil }
                let rel = Self.findByteNEON(base + offset, count: maxPos &- offset &+ 1, target: pattern[index])
                guard rel >= 0 else { return nil }
                offset &+= rel &+ 1
            }
            return fuzzyResult(
                patternCount: patternCount,
                textLength: textLength,
                firstMatchIndex: firstMatchIndex,
                totalDistance: offset &- firstMatchIndex &- patternCount,
                matchedIndices: []
            )
        }

        // Record matched indices in a stack buffer (zero heap allocation on misses
        // and no intermediate [Int] copy on hits).
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: patternCount) { idxBuf -> FuseResult? in
            guard let idxs = idxBuf.baseAddress else { return nil }
            idxs[0] = firstMatchIndex
            var offset = firstMatchIndex &+ 1
            for index in 1..<patternCount {
                let remainingAfter = patternCount &- 1 &- index
                let maxPos = maxLast &- remainingAfter
                guard offset <= maxPos else { return nil }
                let rel = Self.findByteNEON(base + offset, count: maxPos &- offset &+ 1, target: pattern[index])
                guard rel >= 0 else { return nil }
                let matchIndex = offset &+ rel
                idxs[index] = matchIndex
                offset = matchIndex &+ 1
            }
            let totalDistance = offset &- firstMatchIndex &- patternCount
            let denom = Double(max(1, textLength))
            let consecutiveBonus = 1.0 - (Double(totalDistance) / denom)
            let startBonus = 1.0 - (Double(firstMatchIndex) / denom)
            let coverageRatio = Double(patternCount) / denom
            let score = 1.0 - (consecutiveBonus * 0.5 + startBonus * 0.3 + coverageRatio * 0.2)
            guard score <= threshold else { return nil }

            var ranges: [Range<Int>] = []
            ranges.reserveCapacity(patternCount)
            var rangeStart = idxs[0]
            var rangeEnd = idxs[0]
            for i in 1..<patternCount {
                let cur = idxs[i]
                if cur == rangeEnd &+ 1 {
                    rangeEnd = cur
                } else {
                    ranges.append(rangeStart..<(rangeEnd &+ 1))
                    rangeStart = cur
                    rangeEnd = cur
                }
            }
            ranges.append(rangeStart..<(rangeEnd &+ 1))
            return FuseResult(score: score, ranges: ranges)
        }
    }
    #endif

    nonisolated private func fuzzyMatch<Pattern: Collection, Text: Sequence>(
        pattern: Pattern,
        in text: Text,
        includeRanges: Bool,
        exactTextLength: Int? = nil
    ) -> FuseResult? where Pattern.Element == Text.Element, Text.Element: Equatable {
        guard !pattern.isEmpty else { return nil }

        let patternCount = pattern.count
        var matchedIndices: [Int] = []
        if includeRanges { matchedIndices.reserveCapacity(patternCount) }
        var patternIndex = pattern.startIndex
        var firstMatchIndex = 0
        var lastMatchIndex = -1
        var totalDistance = 0
        var textLength = 0

        for char in text {
            if patternIndex != pattern.endIndex && char == pattern[patternIndex] {
                if includeRanges { matchedIndices.append(textLength) }
                if lastMatchIndex >= 0 { totalDistance += textLength - lastMatchIndex - 1 }
                else { firstMatchIndex = textLength }
                lastMatchIndex = textLength
                pattern.formIndex(after: &patternIndex)
                if exactTextLength != nil && patternIndex == pattern.endIndex { break }
            }
            textLength += 1
        }
        guard patternIndex == pattern.endIndex else { return nil }
        return fuzzyResult(
            patternCount: patternCount, textLength: exactTextLength ?? textLength,
            firstMatchIndex: firstMatchIndex, totalDistance: totalDistance, matchedIndices: matchedIndices
        )
    }

    nonisolated private func fuzzyResult(
        patternCount: Int, textLength: Int, firstMatchIndex: Int,
        totalDistance: Int, matchedIndices: [Int]
    ) -> FuseResult? {
        let denom = Double(max(1, textLength))
        let consecutiveBonus = 1.0 - (Double(totalDistance) / denom)
        let startBonus = 1.0 - (Double(firstMatchIndex) / denom)
        let coverageRatio = Double(patternCount) / denom
        let score = 1.0 - (consecutiveBonus * 0.5 + startBonus * 0.3 + coverageRatio * 0.2)
        guard score <= threshold else { return nil }
        return FuseResult(score: score, ranges: convertToRanges(matchedIndices))
    }

    nonisolated private func convertToRanges(_ indices: [Int]) -> [Range<Int>] {
        guard !indices.isEmpty else { return [] }
        var ranges: [Range<Int>] = []
        var rangeStart = indices[0], rangeEnd = indices[0]
        for i in 1..<indices.count {
            if indices[i] == rangeEnd + 1 { rangeEnd = indices[i] }
            else { ranges.append(rangeStart..<(rangeEnd + 1)); rangeStart = indices[i]; rangeEnd = indices[i] }
        }
        ranges.append(rangeStart..<(rangeEnd + 1))
        return ranges
    }

    nonisolated enum RawASCIIScoreResult {
        case match(Double), noMatch, needsUnicodeFallback
    }

    /// Zero-allocation case-insensitive score-only ASCII fast path on raw (un-lowercased) text.
    nonisolated func scoreRawASCII(
        _ pattern: Pattern, in rawText: String, thresholdOverride: Double? = nil
    ) -> RawASCIIScoreResult {
        #if DECK_NEON_KERNELS
        guard let ascii = pattern.ascii, !ascii.isEmpty, !rawText.isEmpty else {
            return rawText.isEmpty || pattern.lowercased.isEmpty ? .noMatch : .needsUnicodeFallback
        }
        let effThreshold = thresholdOverride.map { min(threshold, $0) } ?? threshold
        let result: RawASCIIScoreResult? = rawText.utf8.withContiguousStorageIfAvailable { hayBuf in
            guard let hayBase = hayBuf.baseAddress else { return .noMatch }
            return ascii.withUnsafeBufferPointer { patBuf in
                guard let patBase = patBuf.baseAddress else { return .noMatch }
                let score = deck_fuse_score_ci_ascii_neon(hayBase, hayBuf.count, patBase, patBuf.count, effThreshold)
                if score >= 0.0 { return .match(score) }
                return score == -1.0 ? .noMatch : .needsUnicodeFallback
            }
        }
        return result ?? .needsUnicodeFallback
        #else
        return .needsUnicodeFallback
        #endif
    }

    /// Score-only match on already-lowercased text (zero `[Range<Int>]` allocations).
    nonisolated func scoreLowercased(_ pattern: Pattern, in lowercasedText: String) -> Double? {
        searchLowercased(pattern, in: lowercasedText, includeRanges: false)?.score
    }
}
