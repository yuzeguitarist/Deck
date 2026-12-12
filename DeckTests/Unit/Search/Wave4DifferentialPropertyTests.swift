// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("Wave 4 NEON Microkernel Differential & Boundary Verification")
struct Wave4DifferentialPropertyTests {

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    private static func icuLexicalKey(_ text: String) -> String {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: posixLocale
        )
        return folded
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func icuLexicalStrength(
        queryKey: String, rawQuery: String, text: String, title: String, appName: String
    ) -> Int {
        guard !queryKey.isEmpty else { return 0 }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleKey = trimmedTitle.isEmpty ? "" : icuLexicalKey(trimmedTitle)
        if !titleKey.isEmpty && titleKey == queryKey { return 4 }

        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedText.isEmpty {
            let exactLimit = max(queryKey.count * 4, queryKey.count + 64)
            if trimmedText.index(trimmedText.startIndex, offsetBy: exactLimit + 1, limitedBy: trimmedText.endIndex) == nil,
               icuLexicalKey(trimmedText) == queryKey {
                return 4
            }
        }
        if !titleKey.isEmpty && titleKey.contains(queryKey) { return 3 }

        if !text.isEmpty {
            let q = rawQuery.isEmpty ? queryKey : rawQuery
            if text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], range: nil, locale: posixLocale) != nil {
                return 2
            }
            let fallbackLimit = max(queryKey.count * 8, queryKey.count + 128)
            if text.index(text.startIndex, offsetBy: fallbackLimit + 1, limitedBy: text.endIndex) == nil,
               icuLexicalKey(text).contains(queryKey) {
                return 2
            }
        }

        let trimmedApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedApp.isEmpty && icuLexicalKey(trimmedApp).contains(queryKey) { return 1 }
        return 0
    }

    #if DECK_NEON_KERNELS

    @Test("deck_fuse_search_ascii_ranges_neon matches FuseSearch and range invariants across 1,500 inputs")
    func fuseRangesNeonDifferential() {
        var rng = SplitMix64(state: 0xDECA_2026_0401)
        let alphabet = Array("abcdef0123 \t\n-_.:/xyz".utf8)
        let thresholds: [Double] = [0.0, 0.25, 0.6, 0.9]
        let patLengths = [1, 2, 3, 4, 5, 6, 7, 8, 9, 12, 16, 17, 24]

        for trial in 0..<1_500 {
            let len: Int
            if trial < Wave2DifferentialPropertyTests.boundaryLengths.count {
                len = Wave2DifferentialPropertyTests.boundaryLengths[trial]
            } else {
                len = Int.random(in: 0...260, using: &rng)
            }
            let pad = Int.random(in: 0...15, using: &rng)
            var padded = [UInt8](repeating: UInt8(ascii: "!"), count: pad + len)
            for i in 0..<len {
                padded[pad + i] = alphabet[Int.random(in: 0..<alphabet.count, using: &rng)]
            }
            let hay = Array(padded[pad..<(pad + len)])
            let patLen = patLengths[trial % patLengths.count]
            var pat = [UInt8](repeating: 0, count: patLen)
            if len > 0 && trial % 3 != 0 {
                let start = Int.random(in: 0..<len, using: &rng)
                for k in 0..<patLen {
                    pat[k] = hay[min(len - 1, start + (trial % 3 == 1 ? k : k * 2))]
                }
            } else {
                for k in 0..<patLen {
                    pat[k] = alphabet[Int.random(in: 0..<alphabet.count, using: &rng)]
                }
            }

            let threshold = thresholds[trial % thresholds.count]
            var out = DeckFuseMatchOutput()
            var pairs = [Int32](repeating: -99, count: patLen * 2)
            let rc: Int32 = padded.withUnsafeBufferPointer { hBuf in
                let hPtr = hBuf.baseAddress!.advanced(by: pad)
                return pat.withUnsafeBufferPointer { pBuf in
                    pairs.withUnsafeMutableBufferPointer { rBuf in
                        deck_fuse_search_ascii_ranges_neon(hPtr, len, pBuf.baseAddress, patLen, threshold, rBuf.baseAddress, &out)
                    }
                }
            }

            var refIndices = [Int32](repeating: -1, count: patLen)
            var refScore = 0.0
            var refScalars = 0
            var refExact: Int64 = -1
            let refRC: Int32 = padded.withUnsafeBufferPointer { hBuf in
                let hPtr = hBuf.baseAddress!.advanced(by: pad)
                return pat.withUnsafeBufferPointer { pBuf in
                    refIndices.withUnsafeMutableBufferPointer { iBuf in
                        deck_fuse_search_ascii_or_classify_neon(
                            hPtr, len, pBuf.baseAddress, patLen, threshold, 1,
                            iBuf.baseAddress, &refScore, &refScalars, &refExact
                        )
                    }
                }
            }

            #expect(rc == refRC, "trial=\(trial) rc=\(rc) refRC=\(refRC)")
            let text = String(decoding: hay, as: UTF8.self)
            let patStr = String(decoding: pat, as: UTF8.self)
            let fuse = FuseSearch(threshold: threshold)
            let swiftRes = fuse.searchLowercased(FuseSearch.Pattern(lowercased: patStr), in: text, includeRanges: true)

            if rc == 4 {
                #expect(out.exact_start == refExact)
                #expect(swiftRes?.score == 0.0)
                #expect(swiftRes?.ranges == [Int(out.exact_start)..<(Int(out.exact_start) + patLen)])
            } else if rc == 5 {
                #expect(out.score.bitPattern == refScore.bitPattern)
                #expect(out.range_count >= 1 && out.range_count <= patLen)
                var merged: [Range<Int>] = []
                var covered = 0
                for r in 0..<out.range_count {
                    let lo = Int(pairs[r * 2])
                    let hi = Int(pairs[r * 2 + 1])
                    #expect(lo >= 0 && lo < hi && hi <= len)
                    if let prev = merged.last { #expect(prev.upperBound < lo) }
                    covered += (hi - lo)
                    merged.append(lo..<hi)
                }
                #expect(covered == patLen)
                #expect(swiftRes?.score.bitPattern == out.score.bitPattern)
                #expect(swiftRes?.ranges == merged)
            } else if rc == 3 {
                #expect(swiftRes == nil)
            }
        }

        // Verify leading CJK early bailout, trailing CR, and trailing UTF-8 return non-ASCII codes.
        let specialCases: [(String, Int32)] = [
            ("剪贴板性能 deck benchmark", 1),
            ("deck benchmark\r\n", 0),
            ("deck benchmark café", 1),
            (String(repeating: "a", count: 4_110) + "é", 1),
        ]
        for (hayStr, expectedRC) in specialCases {
            var out = DeckFuseMatchOutput()
            var pairs = [Int32](repeating: 0, count: 16)
            let rc = Array(hayStr.utf8).withUnsafeBufferPointer { hBuf in
                Array("deck".utf8).withUnsafeBufferPointer { pBuf in
                    pairs.withUnsafeMutableBufferPointer { rBuf in
                        deck_fuse_search_ascii_ranges_neon(hBuf.baseAddress, hBuf.count, pBuf.baseAddress, pBuf.count, 0.6, rBuf.baseAddress, &out)
                    }
                }
            }
            #expect(rc == expectedRC, "special hay=\(hayStr.prefix(24)) rc=\(rc) expected=\(expectedRC)")
        }
    }

    @Test("deck_exact_ascii_contains_neon short (<=16B) and long (>16B, >256B) query paths match Foundation")
    func exactAsciiShortAndLongQueryDifferential() {
        var rng = SplitMix64(state: 0xDECA_2026_0402)
        let alphabet = Array("abcXYZ0123 \t\n-_.:/".utf8)
        let queryLens = [1, 2, 3, 7, 15, 16, 17, 32, 64, 260]

        for trial in 0..<800 {
            let hayLen = trial < Wave2DifferentialPropertyTests.boundaryLengths.count
                ? Wave2DifferentialPropertyTests.boundaryLengths[trial]
                : Int.random(in: 0...360, using: &rng)
            var hay = [UInt8](repeating: 0, count: hayLen)
            for i in 0..<hayLen { hay[i] = alphabet[Int.random(in: 0..<alphabet.count, using: &rng)] }

            let qLen = queryLens[trial % queryLens.count]
            var q = [UInt8](repeating: 0, count: qLen)
            if hayLen >= qLen && trial % 2 == 0 {
                let start = Int.random(in: 0...(hayLen - qLen), using: &rng)
                for k in 0..<qLen {
                    let b = hay[start + k]
                    q[k] = (b >= 97 && b <= 122 && (k & 1) == 0) ? (b & ~0x20) : b
                }
            } else {
                for k in 0..<qLen { q[k] = alphabet[Int.random(in: 0..<alphabet.count, using: &rng)] }
            }

            let hayStr = String(decoding: hay, as: UTF8.self)
            let qStr = String(decoding: q, as: UTF8.self)
            let expected = hayStr.range(of: qStr, options: .caseInsensitive) != nil
            let rc: Int32 = hay.withUnsafeBufferPointer { hBuf in
                q.withUnsafeBufferPointer { qBuf in
                    deck_exact_ascii_contains_neon(hBuf.baseAddress, hBuf.count, qBuf.baseAddress, qBuf.count)
                }
            }
            #expect(rc == (expected ? 1 : 0), "trial=\(trial) hayLen=\(hayLen) qLen=\(qLen) rc=\(rc) expected=\(expected)")
        }

        // Explicit nil haystack pointer with length 0 and trailing CR/UTF-8/tab/LF bailouts.
        func callExact(_ qStr: String, _ hStr: String) -> Int32 {
            let qb = Array(qStr.utf8), hb = Array(hStr.utf8)
            return hb.withUnsafeBufferPointer { hBuf in
                qb.withUnsafeBufferPointer { qBuf in
                    deck_exact_ascii_contains_neon(hBuf.baseAddress, hBuf.count, qBuf.baseAddress, qBuf.count)
                }
            }
        }
        let needle = Array("launch".utf8)
        let rcNil = needle.withUnsafeBufferPointer { deck_exact_ascii_contains_neon(nil, 0, $0.baseAddress, $0.count) }
        #expect(rcNil == 0)
        #expect(callExact("launch", "hello launch\r") == -1)
        #expect(callExact("launch", "hello launch café") == -1)
        #expect(callExact("launch\r", "hello launch") == -1)
        #expect(callExact("launch", "hello\tlaunch\n") == 1)
    }

    @Test("deck_is_ascii_and_no_cr_neon classifies ASCII, CR, and non-ASCII across every boundary")
    func lexicalIsAsciiAndNoCrBoundaries() {
        for len in [0, 1, 2, 15, 16, 17, 31, 32, 63, 64, 65, 127, 128, 129, 193] {
            var buf = [UInt8](repeating: UInt8(ascii: "a"), count: len)
            let clean = buf.withUnsafeBufferPointer { deck_is_ascii_and_no_cr_neon($0.baseAddress, $0.count) }
            #expect(clean == 1, "clean len=\(len)")
            guard len > 0 else { continue }
            for pos in Set([0, min(1, len - 1), min(15, len - 1), min(16, len - 1), min(63, len - 1), min(64, len - 1), len - 1]) {
                buf[pos] = 0x0D
                let withCR = buf.withUnsafeBufferPointer { deck_is_ascii_and_no_cr_neon($0.baseAddress, $0.count) }
                #expect(withCR == 0, "CR at pos=\(pos) len=\(len)")
                buf[pos] = 0xC3
                let withNonASCII = buf.withUnsafeBufferPointer { deck_is_ascii_and_no_cr_neon($0.baseAddress, $0.count) }
                #expect(withNonASCII == -1, "non-ASCII at pos=\(pos) len=\(len)")
                buf[pos] = UInt8(ascii: "a")
            }
        }
    }

    private static func callLexicalRaw(
        queryKey: String, rawQuery: String, text: String, title: String, appName: String
    ) -> Int32 {
        let qk = Array(queryKey.utf8), rq = Array(rawQuery.utf8)
        let tb = Array(text.utf8), tib = Array(title.utf8), ab = Array(appName.utf8)
        let emptyByte: UInt8 = 0
        return withUnsafePointer(to: emptyByte) { ep in
            qk.withUnsafeBufferPointer { qkBuf in
                rq.withUnsafeBufferPointer { rqBuf in
                    tb.withUnsafeBufferPointer { tBuf in
                        tib.withUnsafeBufferPointer { tiBuf in
                            ab.withUnsafeBufferPointer { aBuf in
                                let qkBase = qkBuf.baseAddress ?? ep
                                let qkIsASCII = deck_is_ascii_neon(qkBase, qkBuf.count)
                                let qkChars = qkIsASCII != 0 ? qkBuf.count : queryKey.count
                                return deck_lexical_match_strength_raw_neon(
                                    tBuf.baseAddress ?? ep, tBuf.count,
                                    tiBuf.baseAddress ?? ep, tiBuf.count,
                                    aBuf.baseAddress ?? ep, aBuf.count,
                                    qkBase, qkBuf.count, qkChars, qkIsASCII,
                                    rqBuf.baseAddress ?? ep, rqBuf.count
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    @Test("deck_lexical_match_strength_raw_neon matches ICU oracle including Z3 non-canonical whitespace witness")
    func lexicalMatchStrengthRawDifferential() {
        var rng = SplitMix64(state: 0xDECA_2026_0403)
        let tokens = [
            "Launch", "launch", "Deck", "SQLite", "Safari", "Digital Color Meter",
            "Notes", "café", "CAFE", "剪贴板", "性能", "foo", "bar", "a", "b",
            "  ", "\t", "\n", "\u{3000}", "🚀", "Friday’s",
        ]
        let queries = [
            ("launch", "launch"),
            ("launch", "LAUNCH"),
            ("cafe", "Café"),
            ("a b", "a   b"),
            ("a  b", "a  b"),          // Z3 SAT non-canonical whitespace witness
            ("剪贴板", "剪贴板"),
            ("safari", "Safari"),
            ("deck sqlite", "  Deck\t\tSQLite "),
        ]

        // Direct explicit check of Z3 SAT non-canonical qkey witness ("a  b") against ICU oracle.
        let z3WitnessTexts = ["a  b", "a   b", "x a  b y", "x a   b y", "a\tb", "a b"]
        for t in z3WitnessTexts {
            let expected = Self.icuLexicalStrength(queryKey: "a  b", rawQuery: "a  b", text: t, title: t, appName: "")
            let rc = Self.callLexicalRaw(queryKey: "a  b", rawQuery: "a  b", text: t, title: t, appName: "")
            #expect(rc >= 0 && Int(rc) == expected, "Z3 witness text=\(t.debugDescription) rc=\(rc) expected=\(expected)")
        }

        // Randomized differential sweep across 800 items (same_title_text true/false, short/long apps, ASCII/CJK/emoji).
        for trial in 0..<800 {
            let (qkey, rawQ) = queries[trial % queries.count]
            let nParts = Int.random(in: 0...8, using: &rng)
            var parts: [String] = []
            for _ in 0..<nParts { parts.append(tokens[Int.random(in: 0..<tokens.count, using: &rng)]) }
            let text = parts.joined(separator: trial % 4 == 0 ? "  " : " ")
            let title = trial % 2 == 0 ? text : (trial % 5 == 0 ? "" : tokens[Int.random(in: 0..<tokens.count, using: &rng)])
            let app = trial % 3 == 0 ? "Safari" : (trial % 3 == 1 ? "Digital Color Meter" : "备忘录 Notes")

            let expected = Self.icuLexicalStrength(queryKey: qkey, rawQuery: rawQ, text: text, title: title, appName: app)
            let rc = Self.callLexicalRaw(queryKey: qkey, rawQuery: rawQ, text: text, title: title, appName: app)
            if rc >= 0 {
                #expect(Int(rc) == expected, "trial=\(trial) qkey=\(qkey) rawQ=\(rawQ) rc=\(rc) expected=\(expected)")
            }
        }
    }

    #endif
}
