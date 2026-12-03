// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
#if canImport(Darwin)
import Darwin
#endif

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
    nonisolated func prepareLowercasedText(_ text: String) -> String {
        text.lowercased()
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

    /// One pass over UTF-8: whether every scalar is simple, whether it is all
    /// byte-search ASCII, and the scalar count. 16 bytes per step on the ASCII path.
    nonisolated static func classifySimpleText(_ bytes: UnsafeBufferPointer<UInt8>) -> (isSimple: Bool, isASCII: Bool, scalarCount: Int) {
        guard let base = bytes.baseAddress else { return (true, true, 0) }
        let count = bytes.count
        var index = 0
        var scalars = 0
        var isASCII = true
        let low = SIMD16<UInt8>(repeating: 0x20)
        let high = SIMD16<UInt8>(repeating: 0x7E)
        while index < count {
            if index + 16 <= count {
                let chunk = UnsafeRawPointer(base + index).loadUnaligned(as: SIMD16<UInt8>.self)
                if all((chunk .>= low) .& (chunk .<= high)) {
                    index += 16
                    scalars += 16
                    continue
                }
            }
            let lead = base[index]
            if lead < 0x80 {
                guard isByteSearchCharacter(lead) else { return (false, false, 0) }
                index += 1
            } else {
                isASCII = false
                let length: Int
                var value: UInt32
                switch lead {
                case 0xC2...0xDF: length = 2; value = UInt32(lead & 0x1F)
                case 0xE0...0xEF: length = 3; value = UInt32(lead & 0x0F)
                default: return (false, false, 0)  // 4-byte scalars are never simple
                }
                guard index + length <= count else { return (false, false, 0) }
                for offset in 1..<length {
                    value = (value << 6) | UInt32(base[index + offset] & 0x3F)
                }
                guard isSimpleScalar(value) else { return (false, false, 0) }
                index += length
            }
            scalars += 1
        }
        return (true, isASCII, scalars)
    }

    nonisolated private static func scalarCount(_ base: UnsafePointer<UInt8>, from start: Int, to end: Int) -> Int {
        var count = 0
        var index = start
        while index < end {
            if base[index] & 0xC0 != 0x80 { count += 1 }
            index += 1
        }
        return count
    }

    /// Exact then greedy fuzzy match on simple text, in scalar (= Character) indices.
    /// Same results as `searchCharacters` for simple text, without grapheme iteration.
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

        var matched: [Int] = []
        matched.reserveCapacity(patternScalars.count)
        var byteOffset = 0
        var scalarOffset = 0
        for scalar in patternScalars {
            let hit = scalar.withUnsafeBufferPointer { needle -> UnsafeMutableRawPointer? in
                memmem(base + byteOffset, bytes.count - byteOffset, needle.baseAddress!, needle.count)
            }
            guard let hit else { return nil }
            let position = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
            let index = scalarOffset + Self.scalarCount(base, from: byteOffset, to: position)
            matched.append(index)
            byteOffset = position + scalar.count
            scalarOffset = index + 1
        }
        let first = matched[0]
        return fuzzyResult(
            patternCount: patternScalars.count,
            textLength: textScalarCount,
            firstMatchIndex: first,
            totalDistance: matched[matched.count - 1] - first + 1 - patternScalars.count,
            matchedIndices: includeRanges ? matched : []
        )
    }

    nonisolated static func isByteSearchCharacter(_ byte: UInt8) -> Bool {
        (0x20...0x7E).contains(byte) || byte == 0x09 || byte == 0x0A
    }

    /// Search using pre-lowercased inputs and the query prepared once across all rows.
    nonisolated func searchLowercased(
        _ pattern: Pattern,
        in lowercasedText: String,
        includeRanges: Bool = true
    ) -> FuseResult? {
        guard !pattern.lowercased.isEmpty, !lowercasedText.isEmpty else { return nil }

        #if canImport(Darwin)
        if let simpleScalars = pattern.simpleScalars,
           let result = lowercasedText.utf8.withContiguousStorageIfAvailable({ bytes -> FuseResult? in
               // A combining mark beyond a byte hit can change its Unicode match, so
               // byte search is only used when every scalar is simple.
               let shape = Self.classifySimpleText(bytes)
               guard shape.isSimple else {
                   return searchCharacters(pattern, in: lowercasedText, includeRanges: includeRanges)
               }
               guard shape.isASCII, let ascii = pattern.ascii else {
                   return searchSimpleText(
                       pattern,
                       scalars: simpleScalars,
                       in: bytes,
                       textScalarCount: shape.scalarCount,
                       includeRanges: includeRanges
                   )
               }
               return ascii.withUnsafeBufferPointer { needle in
                   guard let base = bytes.baseAddress, let needleBase = needle.baseAddress else { return nil }
                   if let match = memmem(base, bytes.count, needleBase, needle.count) {
                       guard includeRanges else { return FuseResult(score: 0, ranges: []) }
                       let start = base.distance(to: match.assumingMemoryBound(to: UInt8.self))
                       return FuseResult(score: 0, ranges: [start..<(start + needle.count)])
                   }
                   if bytes.count >= 64 && needle.count <= maxPatternLength {
                       return fuzzyMatchBytes(needle, base: base, textLength: bytes.count, includeRanges: includeRanges)
                   }
                   return fuzzyMatch(pattern: needle, in: bytes, includeRanges: includeRanges, exactTextLength: bytes.count)
               }
           }) {
            return result
        }
        #endif

        return searchCharacters(pattern, in: lowercasedText, includeRanges: includeRanges)
    }

    nonisolated private func searchCharacters(
        _ pattern: Pattern,
        in lowercasedText: String,
        includeRanges: Bool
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
        includeRanges: Bool
    ) -> FuseResult? {
        var matchedIndices: [Int] = []
        if includeRanges { matchedIndices.reserveCapacity(pattern.count) }
        var offset = 0
        var firstMatchIndex = 0
        for (index, byte) in pattern.enumerated() {
            let remaining = textLength - offset
            guard remaining >= pattern.count - index,
                  let match = memchr(base.advanced(by: offset), Int32(byte), remaining) else { return nil }
            let matchIndex = base.distance(to: match.assumingMemoryBound(to: UInt8.self))
            if index == 0 { firstMatchIndex = matchIndex }
            if includeRanges { matchedIndices.append(matchIndex) }
            offset = matchIndex + 1
        }
        // The matched span minus its matched bytes is the sum of the gaps.
        return fuzzyResult(
            patternCount: pattern.count,
            textLength: textLength,
            firstMatchIndex: firstMatchIndex,
            totalDistance: offset - firstMatchIndex - pattern.count,
            matchedIndices: matchedIndices
        )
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

                if lastMatchIndex >= 0 {
                    let gap = textLength - lastMatchIndex - 1
                    totalDistance += gap
                } else {
                    firstMatchIndex = textLength
                }

                lastMatchIndex = textLength
                pattern.formIndex(after: &patternIndex)
                if exactTextLength != nil && patternIndex == pattern.endIndex { break }
            }
            textLength += 1
        }

        guard patternIndex == pattern.endIndex else { return nil }

        return fuzzyResult(
            patternCount: patternCount,
            textLength: exactTextLength ?? textLength,
            firstMatchIndex: firstMatchIndex,
            totalDistance: totalDistance,
            matchedIndices: matchedIndices
        )
    }

    nonisolated private func fuzzyResult(
        patternCount: Int,
        textLength: Int,
        firstMatchIndex: Int,
        totalDistance: Int,
        matchedIndices: [Int]
    ) -> FuseResult? {
        // Calculate score based on:
        // 1. How consecutive the matches are
        // 2. How early in the text the matches start
        // 3. The ratio of matched characters to total text length

        let denom = Double(max(1, textLength))
        let consecutiveBonus = 1.0 - (Double(totalDistance) / denom)
        let startBonus = 1.0 - (Double(firstMatchIndex) / denom)
        let coverageRatio = Double(patternCount) / denom

        let score = 1.0 - (consecutiveBonus * 0.5 + startBonus * 0.3 + coverageRatio * 0.2)

        guard score <= threshold else { return nil }

        let ranges = convertToRanges(matchedIndices)

        return FuseResult(score: score, ranges: ranges)
    }

    nonisolated private func convertToRanges(_ indices: [Int]) -> [Range<Int>] {
        guard !indices.isEmpty else { return [] }

        var ranges: [Range<Int>] = []
        var rangeStart = indices[0]
        var rangeEnd = indices[0]

        for i in 1..<indices.count {
            if indices[i] == rangeEnd + 1 {
                rangeEnd = indices[i]
            } else {
                ranges.append(rangeStart..<(rangeEnd + 1))
                rangeStart = indices[i]
                rangeEnd = indices[i]
            }
        }

        ranges.append(rangeStart..<(rangeEnd + 1))

        return ranges
    }
}
