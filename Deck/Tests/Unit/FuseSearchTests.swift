import Foundation
import Testing

/// The byte-level fast path is valid only if, for text made of "simple" scalars,
/// Characters are scalars and Character equality is scalar equality. These tests
/// check both facts for every scalar in the set, then compare the fast path with a
/// Character-based reference on random inputs.
@Suite("Fuzzy search")
struct FuseSearchTests {
    nonisolated static let simpleScalars: [Unicode.Scalar] = (0...0xFFFF).compactMap { value in
        guard FuseSearch.isSimpleScalar(UInt32(value)) else { return nil }
        return Unicode.Scalar(UInt32(value))
    }

    @Test("Every simple scalar is its own Character, next to any neighbour")
    func simpleScalarsNeverCluster() {
        let neighbours: [Unicode.Scalar] = ["x", "\u{4E00}", "\u{3042}", " ", "\n", "\u{E9}"]
        for scalar in Self.simpleScalars {
            let alone = String(scalar)
            #expect(alone.count == 1, "U+\(String(scalar.value, radix: 16))")
            for neighbour in neighbours {
                let before = String(neighbour) + alone
                let after = alone + String(neighbour)
                if before.count != 2 || after.count != 2 {
                    Issue.record("U+\(String(scalar.value, radix: 16)) clusters with U+\(String(neighbour.value, radix: 16))")
                }
            }
        }
    }

    @Test("No two simple scalars are canonically equivalent")
    func simpleScalarsAreCanonicallyDistinct() {
        var seen: [String: UInt32] = [:]
        for scalar in Self.simpleScalars {
            let key = String(scalar).decomposedStringWithCanonicalMapping
            if let other = seen[key] {
                Issue.record("U+\(String(other, radix: 16)) and U+\(String(scalar.value, radix: 16)) are canonically equivalent")
            }
            seen[key] = scalar.value
        }
        #expect(seen.count == Self.simpleScalars.count)
    }

    @Test("Known non-simple scalars stay on the Character path", arguments: [
        0x0D, 0x0301, 0x200D, 0xFE0F, 0x212B, 0x2126, 0xF900, 0xAC00, 0x3099, 0x302A, 0xFF9E, 0x1F600,
    ] as [UInt32])
    func excludedScalars(value: UInt32) {
        #expect(!FuseSearch.isSimpleScalar(value))
    }

    // MARK: Differential test against a Character-based reference

    /// Reference semantics: exact match via `range(of:)`, otherwise greedy subsequence
    /// over Characters, scored as in FuseSearch.
    private func reference(_ pattern: String, _ text: String, threshold: Double = 0.6) -> (Double, [Range<Int>])? {
        if let range = text.range(of: pattern) {
            let start = text.distance(from: text.startIndex, to: range.lowerBound)
            let end = text.distance(from: text.startIndex, to: range.upperBound)
            return (0, [start..<end])
        }
        let wanted = Array(pattern)
        var indices: [Int] = []
        var position = 0
        var length = 0
        for character in text {
            if position < wanted.count, character == wanted[position] {
                indices.append(length)
                position += 1
            }
            length += 1
        }
        guard position == wanted.count, let first = indices.first, let last = indices.last else { return nil }
        let denominator = Double(max(1, length))
        let gaps = last - first + 1 - wanted.count
        let score = 1.0 - ((1.0 - Double(gaps) / denominator) * 0.5
            + (1.0 - Double(first) / denominator) * 0.3
            + (Double(wanted.count) / denominator) * 0.2)
        guard score <= threshold else { return nil }
        var ranges: [Range<Int>] = []
        for index in indices {
            if let lastRange = ranges.last, lastRange.upperBound == index {
                ranges[ranges.count - 1] = lastRange.lowerBound..<(index + 1)
            } else {
                ranges.append(index..<(index + 1))
            }
        }
        return (score, ranges)
    }

    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test("Fast path agrees with the reference on random mixed-script text")
    func matchesReference() {
        // Mostly simple scalars, plus a few that force the Character path.
        let alphabet: [String] = ["a", "b", "c", "e", " ", "\n", "\t", "é", "\u{A0}", "\u{AD}", "ß", "剪", "贴", "板",
                                  "性", "能", "。", "，", "あ", "ア", "ー", "Ａ", "—", "…", "“",
                                  "e\u{301}", "\r\n", "👍", "\u{212B}"]
        var rng = SplitMix64(state: 42)
        let fuse = FuseSearch(threshold: 0.6)
        var fastPathCases = 0
        let simpleAlphabet = alphabet.filter { $0.unicodeScalars.allSatisfy { FuseSearch.isSimpleScalar($0.value) } }
        for iteration in 0..<4_000 {
            let letters = iteration.isMultiple(of: 2) ? simpleAlphabet : alphabet
            let text = (0..<Int.random(in: 0...60, using: &rng)).map { _ in letters.randomElement(using: &rng)! }.joined()
            let pattern: String
            if Bool.random(using: &rng), !text.isEmpty {
                let characters = Array(text)
                let start = Int.random(in: 0..<characters.count, using: &rng)
                let end = min(characters.count, start + Int.random(in: 1...6, using: &rng))
                pattern = String(characters[start..<end].filter { _ in Int.random(in: 0..<4, using: &rng) != 0 })
            } else {
                pattern = (0..<Int.random(in: 1...4, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! }.joined()
            }
            guard !pattern.isEmpty, !text.isEmpty else { continue }
            let prepared = FuseSearch.Pattern(lowercased: pattern)
            if prepared.simpleScalars != nil, text.unicodeScalars.allSatisfy({ FuseSearch.isSimpleScalar($0.value) }) {
                fastPathCases += 1
            }
            let actual = fuse.searchLowercased(prepared, in: text)
            let expected = reference(pattern, text)
            #expect(actual?.score == expected?.0, "pattern \(pattern.debugDescription) text \(text.debugDescription)")
            #expect((actual?.ranges ?? []) == (expected?.1 ?? []), "pattern \(pattern.debugDescription) text \(text.debugDescription)")
        }
        #expect(fastPathCases > 1_000)
    }

    @Test("Ranges are in Character offsets for CJK text")
    func cjkRanges() {
        let fuse = FuseSearch()
        let result = fuse.searchLowercased(FuseSearch.Pattern(lowercased: "贴板"), in: "剪贴板性能 deck")
        #expect(result?.score == 0)
        #expect(result?.ranges == [1..<3])
    }
}
