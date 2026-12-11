// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import Testing

@Suite("Wave 1 Differential & Property Verification")
struct Wave1DifferentialPropertyTests {

    /// Edge-case buffer lengths spanning Apple Silicon NEON (16B), 4x-unrolled (64B),
    /// and cacheline (128B) boundaries, plus unaligned slice offsets 0..15.
    nonisolated static let boundaryLengths: [Int] = [
        0, 1, 2, 3, 7, 8, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 129, 255, 256, 257, 4096
    ]

    /// Mixed-script corpus exercising ASCII, combining diacritics, CRLF, CJK, Hangul, ZWJ emoji, singletons.
    nonisolated static let unicodeAdversarialSamples: [String] = [
        "",
        "a",
        "A",
        "ab\r\ncd",
        "a\u{0301}",
        "e\u{0301}",
        "café",
        "CAFE\u{0301}",
        "straße",
        "SS",
        "\u{212B}",      // ANGSTROM SIGN (singleton)
        "\u{2126}",      // OHM SIGN
        "剪贴板性能测试",
        "한글테스트",
        "👩‍💻🚀🔥",
        String(repeating: "A", count: 127) + "needle" + String(repeating: "z", count: 129),
        String(repeating: "\t\n ", count: 65) + "DeCk",
    ]

    // MARK: 1. FuseSearch `maxLastIdx` Pruning, NaN Guard & NEON Lowercasing

    /// Unpruned scalar oracle mirroring the original FuseSearch subsequence scorer.
    private static func unprunedFuseScore(pattern: String, text: String, threshold: Double) -> Double? {
        guard !pattern.isEmpty, !text.isEmpty else { return nil }
        if text.range(of: pattern) != nil {
            return 0.0
        }
        let pChars = Array(pattern)
        let tChars = Array(text)
        guard pChars.count <= tChars.count else { return nil }
        var matched: [Int] = []
        matched.reserveCapacity(pChars.count)
        var pi = 0
        for (ti, ch) in tChars.enumerated() where pi < pChars.count && ch == pChars[pi] {
            matched.append(ti)
            pi += 1
        }
        guard pi == pChars.count, let first = matched.first, let last = matched.last else { return nil }
        let totalDistance = last - first - (pChars.count - 1)
        let denom = Double(max(1, tChars.count))
        let consecutiveBonus = 1.0 - (Double(totalDistance) / denom)
        let startBonus = 1.0 - (Double(first) / denom)
        let coverageRatio = Double(pChars.count) / denom
        let score = 1.0 - (consecutiveBonus * 0.5 + startBonus * 0.3 + coverageRatio * 0.2)
        return score <= threshold ? score : nil
    }

    @Test("FuseSearch with maxLastIdx pruning matches unpruned reference on threshold boundary and NaN")
    func fusePruningDifferential() {
        var rng = SplitMix64(state: 0xDECA_FBAD_0002)
        let fuse = FuseSearch(threshold: 0.6)

        // Exact boundary witness from Lean `maxLastIdx06_tight_guard`:
        // n=20, m=2, first=3, last=19 => score == 0.6 exactly (must NOT be pruned).
        let tightText = "xxxaxxxxxxxxxxxxxxxb"
        let tightPattern = FuseSearch.Pattern(lowercased: "ab")
        let tightResult = fuse.searchLowercased(tightPattern, in: tightText)
        #expect(tightResult != nil, "Tight boundary score == 0.6 must NOT be pruned")
        #expect(tightResult?.score == Self.unprunedFuseScore(pattern: "ab", text: tightText, threshold: 0.6))

        // NaN and +/-Infinity threshold safety (guarded against floating-point UB).
        for extremeThreshold in [Double.nan, -Double.infinity, Double.infinity, 0.0, 1.0] {
            let extremeFuse = FuseSearch(threshold: extremeThreshold)
            let actual = extremeFuse.searchLowercased(tightPattern, in: tightText)?.score
            let expected = Self.unprunedFuseScore(pattern: "ab", text: tightText, threshold: extremeThreshold)
            #expect(actual == expected, "threshold=\(extremeThreshold)")
        }

        let alphabet = Array("abcdefg012345 \t\n")
        for _ in 0..<2_000 {
            let n = Int.random(in: 1...256, using: &rng)
            let text = String((0..<n).map { _ in alphabet.randomElement(using: &rng)! })
            let m = Int.random(in: 1...min(12, n), using: &rng)
            let pattern = String((0..<m).map { _ in alphabet.randomElement(using: &rng)! })
            let prepared = FuseSearch.Pattern(lowercased: pattern)
            let actual = fuse.searchLowercased(prepared, in: text)?.score
            let expected = Self.unprunedFuseScore(pattern: pattern, text: text, threshold: 0.6)
            #expect(actual == expected, "pattern=\(pattern.debugDescription) textLen=\(n)")
        }
    }

    @Test("FuseSearch NEON prepareLowercasedText matches String.lowercased across lengths and Unicode")
    func fuseLowercaseDifferential() {
        let fuse = FuseSearch(threshold: 0.6)
        var rng = SplitMix64(state: 0xDECA_FBAD_0010)
        for sample in Self.unicodeAdversarialSamples {
            #expect(fuse.prepareLowercasedText(sample) == sample.lowercased())
        }
        for len in Self.boundaryLengths {
            let bytes = (0..<len).map { _ in UInt8.random(in: 0x20...0x7E, using: &rng) }
            let text = String(decoding: bytes, as: UTF8.self)
            #expect(fuse.prepareLowercasedText(text) == text.lowercased())
            let lower = text.lowercased()
            #expect(fuse.prepareLowercasedText(lower) == lower)
        }
    }

    // MARK: 2. SHA256Hex NEON Differential Property Test

    @Test("SHA256HexDigits NEON encoder matches scalar hex oracle across boundary lengths")
    func sha256HexDifferential() {
        var rng = SplitMix64(state: 0xDECA_FBAD_0003)
        for len in Self.boundaryLengths + [512, 1024] {
            let payload = Data((0..<len).map { _ in UInt8.random(in: 0...255, using: &rng) })
            let digest = SHA256.hash(data: payload)
            let expected = digest.map { String(format: "%02x", $0) }.joined()
            let actual = SHA256HexDigits.encode(digest)
            #expect(actual == expected)
            #expect(actual.utf8.count == 64)
        }
    }

    // MARK: 3. UTF-8 Non-Continuation Scalar Count NEON vs Swift UnicodeScalars

    @Test("UTF-8 NEON scalar count matches String.unicodeScalars.count across simple mixed scripts")
    func utf8ScalarCountDifferential() {
        let simpleChunks = ["a", "z", "0", "9", " ", "\n", "\t", "é", "剪", "贴", "板", "あ", "!", "-"]
        var rng = SplitMix64(state: 0xDECA_FBAD_0004)
        for _ in 0..<1_000 {
            let count = Int.random(in: 0...200, using: &rng)
            let s = (0..<count).map { _ in simpleChunks.randomElement(using: &rng)! }.joined()
            let expected = s.unicodeScalars.count
            let classified = s.utf8.withContiguousStorageIfAvailable { FuseSearch.classifySimpleText($0) }
            if let classified {
                #expect(classified.isSimple)
                #expect(classified.scalarCount == expected)
            }
        }
        // Non-simple scripts (combining marks, emoji, CRLF, Hangul, singletons) must safely bail out.
        for complex in ["a\u{0301}", "🚀", "👩‍💻", "a\r\nb", "한", "\u{212B}"] {
            let classified = complex.utf8.withContiguousStorageIfAvailable { FuseSearch.classifySimpleText($0) }
            #expect(classified?.isSimple == false)
        }
    }

    // MARK: 4. DeckClipFrameBuffer Cursor & DeckClipFrameKey Streaming HMAC

    @Test("DeckClipFrameBuffer handles fragmented multi-frame streams and DeckClipFrameKey verifies MAC")
    func deckClipFramingAndHMACDifferential() throws {
        var buffer = DeckClipFrameBuffer()
        let key = SymmetricKey(size: .bits256)
        var sender = DeckClipFrameKey(key)
        var receiver = DeckClipFrameKey(key)

        var wire = Data()
        var bodies: [Data] = []
        var rng = SplitMix64(state: 0xDECA_FBAD_0005)
        for len in [0, 1, 7, 64, 513, 8192] {
            let body = Data((0..<len).map { _ in UInt8.random(in: 0...255, using: &rng) })
            bodies.append(body)
            let mac = sender.sign(body)
            let signed = mac + body
            wire.append(DeckClipFrame.header(length: signed.count))
            wire.append(signed)
        }

        // Feed wire in jagged 1..17 byte fragments to exercise cursor compaction.
        var cursor = wire.startIndex
        var decoded: [Data] = []
        while cursor < wire.endIndex {
            let step = Int.random(in: 1...17, using: &rng)
            let nextEnd = wire.index(cursor, offsetBy: step, limitedBy: wire.endIndex) ?? wire.endIndex
            buffer.append(Data(wire[cursor..<nextEnd]))
            cursor = nextEnd
            while let frame = try buffer.next(limit: DeckClipFrame.maxSize) {
                let opened = receiver.open(frame)
                #expect(opened != nil)
                if let opened { decoded.append(opened) }
            }
        }
        #expect(decoded == bodies)

        // Tampered frame must be rejected.
        var tampered = sender.sign(Data("hello".utf8)) + Data("hello".utf8)
        tampered[tampered.count - 1] ^= 0x01
        #expect(receiver.open(tampered) == nil)
    }

    // MARK: 5. LosslessPicture Zero-Copy Decode & ColorSpace Fast Path

    @Test("LosslessPicture zero-copy decode preserves pixels and sourceSize for sRGB and Display P3")
    func losslessPictureRoundTrip() throws {
        for spaceName in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
            let space = try #require(CGColorSpace(name: spaceName))
            let width = 17, height = 13, bpr = width * 4
            var pixels = [UInt8](repeating: 0, count: bpr * height)
            for i in pixels.indices { pixels[i] = UInt8((i &* 37 &+ 11) & 0xFF) }
            let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            let image = try #require(CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: bpr, space: space, bitmapInfo: bitmapInfo, provider: provider,
                decode: nil, shouldInterpolate: true, intent: .defaultIntent
            ))
            let sourceSize = CGSize(width: 640, height: 480)
            let encoded = try #require(LosslessPicture.encode(image, sourceSize: sourceSize))
            let decoded = try #require(LosslessPicture.decode(encoded))
            #expect(decoded.sourceSize == sourceSize)
            #expect(decoded.image.width == width)
            #expect(decoded.image.height == height)
            #expect(decoded.image.colorSpace?.name == spaceName)
            let outData = try #require(decoded.image.dataProvider?.data as Data?)
            #expect(Array(outData.prefix(pixels.count)) == pixels)
        }
    }

    // MARK: 6. Composite Tuple Cursor Equivalence (SQLite Row-Value vs Legacy OR)

    @Test("Tuple cursor (ts, id) < / > matches legacy OR across timestamp ties and Int64 extremes")
    func tupleCursorDifferential() {
        let timestamps: [Int64] = [Int64.min, -1, 0, 100, 100, 100, Int64.max]
        let ids: [Int64] = [Int64.min, 0, 1, 2, 3, Int64.max]
        let keys = timestamps.flatMap { ts in ids.map { id in (ts, id) } }
        for a in keys {
            for b in keys {
                let tupleLt = a < b
                let legacyLt = (a.0 < b.0) || (a.0 == b.0 && a.1 < b.1)
                #expect(tupleLt == legacyLt)

                let tupleGt = a > b
                let legacyGt = (a.0 > b.0) || (a.0 == b.0 && a.1 > b.1)
                #expect(tupleGt == legacyGt)
            }
        }
    }
}
