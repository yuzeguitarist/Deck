// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("Wave 3 Zero-Alloc Score-Only Fuse NEON Differential & Property Verification")
struct Wave3DifferentialPropertyTests {

    private static func isByteSearchASCII(_ b: UInt8) -> Bool {
        (b >= 0x20 && b <= 0x7E) || b == 0x09 || b == 0x0A
    }

    /// Unpruned scalar oracle matching FuseSearch's exact IEEE-754 double score on raw ASCII bytes.
    private static func scalarCaseInsensitiveOracle(
        hay: [UInt8], patLower: [UInt8], threshold: Double
    ) -> Double {
        guard !hay.isEmpty, !patLower.isEmpty else { return -1.0 }
        for b in hay {
            guard isByteSearchASCII(b) else { return -2.0 }
        }
        let lowerHay = hay.map { b -> UInt8 in
            (b >= 65 && b <= 90) ? (b | 0x20) : b
        }
        // Exact substring check (always returns 0.0 matching FuseSearch).
        if lowerHay.count >= patLower.count {
            let limit = lowerHay.count - patLower.count
            for start in 0...limit {
                var ok = true
                for k in 0..<patLower.count {
                    if lowerHay[start + k] != patLower[k] { ok = false; break }
                }
                if ok { return 0.0 }
            }
        }
        // Greedy subsequence scan without maxLastIdx pruning.
        var idx = 0
        var first = -1
        var last = -1
        for p in patLower {
            var found = -1
            while idx < lowerHay.count {
                if lowerHay[idx] == p { found = idx; idx += 1; break }
                idx += 1
            }
            guard found >= 0 else { return -1.0 }
            if first < 0 { first = found }
            last = found
        }
        let denom = Double(lowerHay.count)
        let totalDistance = last - first + 1 - patLower.count
        let consecutiveBonus = 1.0 - (Double(totalDistance) / denom)
        let startBonus = 1.0 - (Double(first) / denom)
        let coverageRatio = Double(patLower.count) / denom
        let score = 1.0 - (consecutiveBonus * 0.5 + startBonus * 0.3 + coverageRatio * 0.2)
        return score <= threshold ? score : -1.0
    }

    #if DECK_NEON_KERNELS

    @Test("deck_fuse_score_ci_ascii_neon matches unpruned oracle bit-for-bit across 2,000 mixed-case inputs")
    func scoreCiAsciiNeonDifferential() {
        var rng = SplitMix64(state: 0xDECA_2026_0301)
        let alphabet = Array("abcdefABCDEF0123 \t\n-_.:/XYZxyz".utf8)
        let thresholds: [Double] = [0.0, 0.15, 0.35, 0.6, 0.9]

        for trial in 0..<2_000 {
            let len: Int
            if trial < Wave2DifferentialPropertyTests.boundaryLengths.count {
                len = Wave2DifferentialPropertyTests.boundaryLengths[trial]
            } else {
                len = Int.random(in: 0...320, using: &rng)
            }
            let pad = Int.random(in: 0...15, using: &rng)
            var padded = [UInt8](repeating: UInt8(ascii: "!"), count: pad + len)
            for i in 0..<len {
                padded[pad + i] = alphabet[Int.random(in: 0..<alphabet.count, using: &rng)]
            }
            let hay = Array(padded[pad..<(pad + len)])

            let patLen = Int.random(in: 1...8, using: &rng)
            var pat = [UInt8](repeating: 0, count: patLen)
            if len > 0 && trial % 3 != 0 {
                // Sample a biased subsequence or substring from hay so exact & fuzzy hits get heavy coverage.
                let start = Int.random(in: 0..<len, using: &rng)
                for k in 0..<patLen {
                    let src = hay[min(len - 1, start + (trial % 3 == 1 ? k : k * 2))]
                    pat[k] = (src >= 65 && src <= 90) ? (src | 0x20) : src
                }
            } else {
                for k in 0..<patLen {
                    let raw = alphabet[Int.random(in: 0..<alphabet.count, using: &rng)]
                    pat[k] = (raw >= 65 && raw <= 90) ? (raw | 0x20) : raw
                }
            }

            let threshold = thresholds[trial % thresholds.count]
            let expected = Self.scalarCaseInsensitiveOracle(hay: hay, patLower: pat, threshold: threshold)
            let actual: Double = padded.withUnsafeBufferPointer { hBuf in
                let hayPtr = hBuf.baseAddress!.advanced(by: pad)
                return pat.withUnsafeBufferPointer { pBuf in
                    deck_fuse_score_ci_ascii_neon(hayPtr, len, pBuf.baseAddress, patLen, threshold)
                }
            }
            #expect(actual.bitPattern == expected.bitPattern,
                    "trial=\(trial) len=\(len) patLen=\(patLen) thr=\(threshold) actual=\(actual) expected=\(expected)")
        }
    }

    @Test("deck_fuse_score_ci_ascii_neon honors tight boundary witness, late exact hits, and extreme thresholds")
    func scoreCiAsciiBoundaryAndExtremeThresholds() {
        // Exact boundary witness: n=20, m=2, first=3, last=19 => score == 0.6 exactly.
        let witness = Array("XXXaXXXXXXXXXXXXXXXB".utf8)
        let ab = Array("ab".utf8)
        let exactWitnessScore = witness.withUnsafeBufferPointer { h in
            ab.withUnsafeBufferPointer { p in
                deck_fuse_score_ci_ascii_neon(h.baseAddress, h.count, p.baseAddress, p.count, 0.6)
            }
        }
        let expectedWitness = Self.scalarCaseInsensitiveOracle(hay: witness, patLower: ab, threshold: 0.6)
        #expect(exactWitnessScore.bitPattern == expectedWitness.bitPattern)
        #expect(exactWitnessScore >= 0.0 && exactWitnessScore <= 0.6)

        // Exact substring occurring past fuzzy maxLastIdx must still return 0.0!
        let lateExact = Array(("A" + String(repeating: "x", count: 1998) + "aB").utf8)
        let lateScore = lateExact.withUnsafeBufferPointer { h in
            ab.withUnsafeBufferPointer { p in
                deck_fuse_score_ci_ascii_neon(h.baseAddress, h.count, p.baseAddress, p.count, 0.6)
            }
        }
        #expect(lateScore == 0.0)

        // NaN, -inf, +inf, 0.0 thresholds.
        let fuzzyHay = Array("AxxBxxxxxxxxxxxxxxxx".utf8)
        for thr in [Double.nan, -Double.infinity, -0.1, 0.0, Double.infinity] {
            let expected = Self.scalarCaseInsensitiveOracle(hay: fuzzyHay, patLower: ab, threshold: thr)
            let actual = fuzzyHay.withUnsafeBufferPointer { h in
                ab.withUnsafeBufferPointer { p in
                    deck_fuse_score_ci_ascii_neon(h.baseAddress, h.count, p.baseAddress, p.count, thr)
                }
            }
            #expect(actual.bitPattern == expected.bitPattern, "thr=\(thr) actual=\(actual) expected=\(expected)")
        }

        // Trailing non-byte-search bytes after an early exact match MUST still bail out (-2.0).
        let badTails: [[UInt8]] = [
            [0x0D],                   // CR (CRLF grapheme boundary)
            [0x00],                   // NUL
            [0x7F],                   // DEL
            [0xC3, 0xA9],             // UTF-8 'é'
            [0xCC, 0x81],             // Combining acute accent
        ]
        for tail in badTails {
            let buf = Array("hello AB world ".utf8) + Array(repeating: UInt8(ascii: "z"), count: 120) + tail
            let rc = buf.withUnsafeBufferPointer { h in
                ab.withUnsafeBufferPointer { p in
                    deck_fuse_score_ci_ascii_neon(h.baseAddress, h.count, p.baseAddress, p.count, 0.6)
                }
            }
            #expect(rc == -2.0, "expected -2.0 bailout for tail \(tail), got \(rc)")
        }
    }

    #endif

    @Test("FuseSearch.scoreRawASCII and scoreLowercased match searchLowercased(includeRanges: false)")
    func fuseScoreRawASCIIParity() {
        let fuse = FuseSearch(threshold: 0.6)
        let queries = ["alphneedle", "AlphaNeedle", "Xcode", "a", "foo_bar", "smoothie", "香蕉"]
        let corpus = [
            "AlphaNeedle in a haystack",
            "ALPHANEEDLE",
            "a l p h a n e e d l e",
            "Completely unrelated text 12345",
            "Xcode 26 Build System",
            "Line1\r\nLine2 alphaneedle",
            "café alphaneedle résumé",
            "香蕉牛奶 banana smoothie",
            "short",
            ""
        ]

        for q in queries {
            let pat = FuseSearch.Pattern(lowercased: fuse.prepareLowercasedText(q))
            for text in corpus {
                let lowered = fuse.prepareLowercasedText(text)
                let expected = fuse.searchLowercased(pat, in: lowered, includeRanges: false)?.score
                let scoreOnlyLower = fuse.scoreLowercased(pat, in: lowered)
                #expect(scoreOnlyLower?.bitPattern == expected?.bitPattern)

                switch fuse.scoreRawASCII(pat, in: text) {
                case .match(let s):
                    #expect(expected != nil)
                    #expect(s.bitPattern == expected?.bitPattern)
                case .noMatch:
                    #expect(expected == nil)
                case .needsUnicodeFallback:
                    // Valid whenever query or text contains non-byte-search characters (e.g. CJK, é, \r).
                    let isPureASCII = pat.ascii != nil && text.utf8.allSatisfy(Self.isByteSearchASCII)
                    #if DECK_NEON_KERNELS
                    #expect(!isPureASCII, "Unexpected Unicode fallback for pure ASCII q=\(q) text=\(text)")
                    #else
                    _ = isPureASCII
                    #endif
                }

                // Dynamic thresholdOverride parity: min(priorBest, scoreRawASCII) == min(priorBest, expected).
                let priorBest = 0.25
                let expectedMin = expected.map { min(priorBest, $0) } ?? priorBest
                switch fuse.scoreRawASCII(pat, in: text, thresholdOverride: priorBest) {
                case .match(let s):
                    #expect(min(priorBest, s).bitPattern == expectedMin.bitPattern)
                case .noMatch:
                    #expect(priorBest.bitPattern == expectedMin.bitPattern)
                case .needsUnicodeFallback:
                    break
                }
            }
        }
    }
}
