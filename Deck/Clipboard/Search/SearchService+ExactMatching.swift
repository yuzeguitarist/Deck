// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension SearchService {
    nonisolated struct ExactASCIINeedle {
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

    nonisolated static func prepareExactASCIINeedle(_ query: String) -> ExactASCIINeedle? {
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

    #if DECK_NEON_KERNELS
    @inline(never)
    private nonisolated static func asciiCaseInsensitiveContainsSlow(_ query: String, in text: String) -> Bool? {
        var qCopy = query, tCopy = text
        return qCopy.withUTF8 { qBuf in
            guard qBuf.count > 0, let qBase = qBuf.baseAddress else { return nil }
            return tCopy.withUTF8 { hBuf in
                let rc = deck_exact_ascii_contains_neon(hBuf.baseAddress, hBuf.count, qBase, qBuf.count)
                return rc < 0 ? nil : (rc != 0)
            }
        }
    }
    #endif

    nonisolated static func asciiCaseInsensitiveContains(_ query: String, in text: String) -> Bool? {
        #if DECK_NEON_KERNELS
        let fast: Bool?? = query.utf8.withContiguousStorageIfAvailable { qBuf -> Bool?? in
            guard qBuf.count > 0, let qBase = qBuf.baseAddress else { return .some(nil) }
            return text.utf8.withContiguousStorageIfAvailable { hBuf -> Bool? in
                let rc = deck_exact_ascii_contains_neon(hBuf.baseAddress, hBuf.count, qBase, qBuf.count)
                return rc < 0 ? nil : (rc != 0)
            }
        } ?? nil
        return fast ?? asciiCaseInsensitiveContainsSlow(query, in: text)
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
                let first = nBase[0], firstMask: UInt8 = (first &- 97) <= 25 ? 0x20 : 0x00
                let chosen = qLen == 1 ? (offset: 0, byte: first, mask: firstMask)
                    : chooseSecondAnchor(nBase, needleLen: qLen, first: first)
                let runHay: (UnsafeBufferPointer<UInt8>) -> Bool? = { hayBuf in
                    guard let hBase = hayBuf.baseAddress else { return false }
                    return asciiContainsBuffer(
                        needle: nBase, needleLen: qLen, anchor2Offset: chosen.offset,
                        first: first, firstMask: firstMask, anchor2: chosen.byte, anchor2Mask: chosen.mask,
                        hay: hBase, hayLen: hayBuf.count
                    )
                }
                if let fast = text.utf8.withContiguousStorageIfAvailable(runHay) { return fast }
                var copy = text; return copy.withUTF8(runHay)
            }
        }
        if let fast = query.utf8.withContiguousStorageIfAvailable(runWithQueryBytes) { return fast }
        var qCopy = query; return qCopy.withUTF8(runWithQueryBytes)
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

    nonisolated static func containsExactPrepared(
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

    nonisolated static func containsExactQuery(
        _ query: String, in text: String, options: NSString.CompareOptions
    ) -> Bool {
        guard !text.isEmpty else { return false }
        return (text as NSString).range(of: query, options: options).location != NSNotFound
    }
}
