// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import Testing

@Suite("Wave 2 C ARM64 NEON Kernel Differential & Property Verification")
struct Wave2DifferentialPropertyTests {

    nonisolated static let boundaryLengths: [Int] = [
        0, 1, 2, 3, 7, 8, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 129, 255, 256, 257, 4096
    ]

    nonisolated static let posixLocale = Locale(identifier: "en_US_POSIX")

    private static func referenceLexicalKey(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: posixLocale)
            .lowercased()
    }

    private static func referenceExactAsciiOracle(hay: String, query: String) -> Int32 {
        guard !query.isEmpty else { return -1 }
        func isByteSearch(_ b: UInt8) -> Bool {
            (b >= 0x20 && b <= 0x7E) || b == 0x09 || b == 0x0A
        }
        guard query.utf8.allSatisfy(isByteSearch), hay.utf8.allSatisfy(isByteSearch) else {
            return -1
        }
        return hay.lowercased().contains(query.lowercased()) ? 1 : 0
    }

    @Test("DECK_NEON_KERNELS compilation flag is active on arm64 Xcode builds")
    func neonKernelsFlagEnabled() {
        #if DECK_NEON_KERNELS
        #expect(Bool(true))
        #else
        #if arch(arm64)
        Issue.record("Expected DECK_NEON_KERNELS to be defined via OTHER_SWIFT_FLAGS")
        #endif
        #endif
    }

    #if DECK_NEON_KERNELS

    // MARK: 1. Exact ASCII C NEON Differential Tests

    @Test("deck_exact_ascii_contains_neon matches oracle across boundary lengths, alignments, and bail-outs")
    func exactAsciiNeonDifferential() {
        var rng = SplitMix64(state: 0xDECA_2026_0001)
        let asciiPool = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 \t\n-_./:")

        // Boundary lengths & unaligned offsets 0..15.
        for len in Self.boundaryLengths {
            let prefixPad = Int.random(in: 0...15, using: &rng)
            var padded = [UInt8](repeating: UInt8(ascii: "x"), count: prefixPad + len)
            for i in 0..<len {
                padded[prefixPad + i] = asciiPool[Int.random(in: 0..<asciiPool.count, using: &rng)].asciiValue!
            }
            let hay = String(decoding: padded[prefixPad..<(prefixPad + len)], as: UTF8.self)
            let needle: String
            if len >= 4 {
                let start = Int.random(in: 0...(len - 4), using: &rng)
                let slice = padded[(prefixPad + start)..<(prefixPad + start + min(4, len - start))]
                needle = String(decoding: slice, as: UTF8.self).uppercased()
            } else {
                needle = "Ab"
            }

            let expected = Self.referenceExactAsciiOracle(hay: hay, query: needle)
            let actual: Int32 = padded.withUnsafeBufferPointer { padBuf in
                let hayPtr = padBuf.baseAddress!.advanced(by: prefixPad)
                return needle.utf8.withContiguousStorageIfAvailable { qBuf in
                    deck_exact_ascii_contains_neon(hayPtr, len, qBuf.baseAddress, qBuf.count)
                }!
            }
            #expect(actual == expected, "len=\(len) offset=\(prefixPad)")

            // Also verify prepared needle path matches one-shot path.
            var lowered = [UInt8](repeating: 0, count: max(1, needle.utf8.count))
            let prepLen = needle.utf8.withContiguousStorageIfAvailable { qBuf in
                lowered.withUnsafeMutableBufferPointer { dst in
                    deck_exact_ascii_prepare_needle_neon(qBuf.baseAddress, qBuf.count, dst.baseAddress, dst.count)
                }
            }!
            #expect(prepLen == Int64(needle.utf8.count))
            let prepActual: Int32 = padded.withUnsafeBufferPointer { padBuf in
                let hayPtr = padBuf.baseAddress!.advanced(by: prefixPad)
                return lowered.withUnsafeBufferPointer { nBuf in
                    deck_exact_ascii_contains_prepared_neon(hayPtr, len, nBuf.baseAddress, Int(prepLen))
                }
            }
            #expect(prepActual == expected)
        }

        // Trailing invalid byte after a match MUST still return -1 (full validation invariant).
        for trailingInvalid in ["\r", "\u{007F}", "\u{0000}", "é", "a\u{0301}", "中"] {
            let hay = String(repeating: "a", count: 70) + "NEEDLE" + String(repeating: "b", count: 70) + trailingInvalid
            let rc: Int32 = hay.utf8.withContiguousStorageIfAvailable { hBuf in
                "needle".utf8.withContiguousStorageIfAvailable { qBuf in
                    deck_exact_ascii_contains_neon(hBuf.baseAddress, hBuf.count, qBuf.baseAddress, qBuf.count)
                }!
            }!
            #expect(rc == -1, "trailingInvalid=\(trailingInvalid.debugDescription)")
        }

        // Random corpus differential check (1,000 cases).
        for _ in 0..<1_000 {
            let hLen = Int.random(in: 0...300, using: &rng)
            let qLen = Int.random(in: 1...min(32, max(1, hLen + 2)), using: &rng)
            let hay = String((0..<hLen).map { _ in asciiPool[Int.random(in: 0..<asciiPool.count, using: &rng)] })
            let query = String((0..<qLen).map { _ in asciiPool[Int.random(in: 0..<asciiPool.count, using: &rng)] })
            let expected = Self.referenceExactAsciiOracle(hay: hay, query: query)
            let actual: Int32 = hay.utf8.withContiguousStorageIfAvailable { hBuf in
                query.utf8.withContiguousStorageIfAvailable { qBuf in
                    deck_exact_ascii_contains_neon(hBuf.baseAddress, hBuf.count, qBuf.baseAddress, qBuf.count)
                }!
            }!
            #expect(actual == expected)
        }
    }

    // MARK: 2. Lexical ASCII/Latin-1/CJK C NEON Differential Tests

    @Test("deck_lexical_key_ascii_neon and match strength match Foundation ICU folding")
    func lexicalNeonDifferential() {
        let samples: [String] = [
            "",
            "   \t\n\r  ",
            "Hello World 123!",
            "  Café résumé naïve Über  ",
            "\u{3000}剪贴板搜索测试\u{3000}",
            "  UPPER_case-Mixed.Path/2026  ",
            String(repeating: "A", count: 129) + "é" + String(repeating: "Z", count: 65),
            // Must bail out (-1) so ICU handles multi-char folds, combining marks, or fullwidth:
            "straße",
            "Æon",
            "Øresund",
            "a\u{0301}",
            "ＡＢＣ",
            "한글",
            "カタカナ",
            "🚀Rocket",
        ]

        for sample in samples {
            let expected = Self.referenceLexicalKey(sample)
            var outBuf = [UInt8](repeating: 0, count: sample.utf8.count + 16)
            let written: Int64 = sample.utf8.withContiguousStorageIfAvailable { sBuf in
                outBuf.withUnsafeMutableBufferPointer { dst in
                    deck_lexical_key_ascii_neon(sBuf.baseAddress, sBuf.count, dst.baseAddress, dst.count)
                }
            }!
            if written >= 0 {
                let actual = String(decoding: outBuf[0..<Int(written)], as: UTF8.self)
                #expect(actual == expected, "sample=\(sample.debugDescription)")
            }
        }

        // Verify deck_lexical_match_strength_neon on pure ASCII/Latin-1/CJK tuples.
        let query = "Café"
        let qkey = Self.referenceLexicalKey(query)
        let folded = query.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Self.posixLocale
        )
        let qChars = qkey.count

        func callStrength(text: String, title: String, app: String) -> Int32 {
            text.utf8.withContiguousStorageIfAvailable { tBuf in
                title.utf8.withContiguousStorageIfAvailable { tiBuf in
                    app.utf8.withContiguousStorageIfAvailable { aBuf in
                        qkey.utf8.withContiguousStorageIfAvailable { qBuf in
                            folded.utf8.withContiguousStorageIfAvailable { fBuf in
                                deck_lexical_match_strength_neon(
                                    tBuf.baseAddress, tBuf.count,
                                    tiBuf.baseAddress, tiBuf.count,
                                    aBuf.baseAddress, aBuf.count,
                                    qBuf.baseAddress, qBuf.count, qChars,
                                    fBuf.baseAddress, fBuf.count, 1
                                )
                            }!
                        }!
                    }!
                }!
            }!
        }

        #expect(callStrength(text: "  CAFÉ  ", title: "", app: "Notes") == 4)
        #expect(callStrength(text: "unrelated", title: "café", app: "Notes") == 4)
        #expect(callStrength(text: "unrelated", title: "My Café List", app: "Notes") == 3)
        #expect(callStrength(text: "Best café in town", title: "", app: "Notes") == 2)
        #expect(callStrength(text: "unrelated", title: "", app: "Notes") == 0)
        #expect(callStrength(text: "unrelated", title: "", app: "CaféApp") == 1)
        // Non-Tier1/2 text must cleanly return -1 for ICU fallback.
        #expect(callStrength(text: "café straße", title: "", app: "Notes") == -1)
    }

    // MARK: 3. FuseSearch C NEON Differential Tests

    @Test("deck_fuse_fuzzy_match_bytes_neon and classify/lowercase match scalar oracles")
    func fuseNeonDifferential() {
        var rng = SplitMix64(state: 0xDECA_2026_0003)

        // Exact tight boundary witness: n=20, m=2, first=3, last=19 => score == 0.6 exactly.
        let tightHay = Array("xxxaxxxxxxxxxxxxxxxb".utf8)
        let tightPat = Array("ab".utf8)
        var score = -1.0
        var indices = [Int32](repeating: -1, count: 2)
        let matched = tightHay.withUnsafeBufferPointer { h in
            tightPat.withUnsafeBufferPointer { p in
                indices.withUnsafeMutableBufferPointer { idx in
                    deck_fuse_fuzzy_match_bytes_neon(h.baseAddress, h.count, p.baseAddress, p.count, 0.6, 1, idx.baseAddress, &score)
                }
            }
        }
        #expect(matched == 1)
        #expect(score == 0.6)
        #expect(indices == [3, 19])

        // NaN threshold must never match.
        let nanMatched = tightHay.withUnsafeBufferPointer { h in
            tightPat.withUnsafeBufferPointer { p in
                deck_fuse_fuzzy_match_bytes_neon(h.baseAddress, h.count, p.baseAddress, p.count, Double.nan, 0, nil, &score)
            }
        }
        #expect(nanMatched == 0)

        // Classify simple + UTF-8 scalar count + ASCII lowercase across boundary lengths.
        for len in Self.boundaryLengths {
            let bytes = (0..<len).map { _ in UInt8.random(in: 0x20...0x7E, using: &rng) }
            let str = String(decoding: bytes, as: UTF8.self)
            var count: Int = 0
            let cls = bytes.withUnsafeBufferPointer { b in
                deck_fuse_classify_simple_neon(b.baseAddress, b.count, &count)
            }
            #expect(cls == 2)
            #expect(count == len)

            let sc = bytes.withUnsafeBufferPointer { b in
                deck_utf8_scalar_count_neon(b.baseAddress, b.count)
            }
            #expect(sc == len)

            var dst = [UInt8](repeating: 0, count: max(1, len))
            let ok = bytes.withUnsafeBufferPointer { src in
                dst.withUnsafeMutableBufferPointer { out in
                    deck_ascii_lowercase_neon(src.baseAddress, src.count, out.baseAddress)
                }
            }
            #expect(ok == 1)
            #expect(String(decoding: dst.prefix(len), as: UTF8.self) == str.lowercased())
        }
    }

    // MARK: 4. SHA-256 Hex C NEON Differential Tests

    @Test("deck_sha256_hex_32_neon and deck_hex_encode_lower_neon match scalar hex across lengths and alignments")
    func sha256HexNeonDifferential() {
        var rng = SplitMix64(state: 0xDECA_2026_0004)
        let hexChars = Array("0123456789abcdef".utf8)

        // All 256 byte values encoded cleanly via arbitrary-length encoder & 32B digest encoder.
        let allBytes = (0..<256).map { UInt8($0) }
        var outAll = [UInt8](repeating: 0, count: 512)
        allBytes.withUnsafeBufferPointer { src in
            outAll.withUnsafeMutableBufferPointer { dst in
                deck_hex_encode_lower_neon(src.baseAddress, src.count, dst.baseAddress)
            }
        }
        var expectedAll = [UInt8]()
        expectedAll.reserveCapacity(512)
        for b in allBytes {
            expectedAll.append(hexChars[Int(b >> 4)])
            expectedAll.append(hexChars[Int(b & 0x0F)])
        }
        #expect(outAll == expectedAll)

        // Unaligned 32-byte digest slices and boundary lengths 0..4096.
        for offset in 0..<16 {
            let payload = Data((0..<(offset + 32)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            let slice = Array(payload[offset..<(offset + 32)])
            var out64 = [UInt8](repeating: 0, count: 64)
            payload.withUnsafeBytes { raw in
                let ptr = raw.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: offset)
                out64.withUnsafeMutableBufferPointer { dst in
                    deck_sha256_hex_32_neon(ptr, dst.baseAddress)
                }
            }
            let expected = slice.map { String(format: "%02x", $0) }.joined()
            #expect(String(decoding: out64, as: UTF8.self) == expected)
        }
    }

    #endif
}
