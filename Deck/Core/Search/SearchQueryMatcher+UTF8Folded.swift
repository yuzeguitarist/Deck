// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated extension SearchQueryMatcher {
    // MARK: - Zero-Allocation UTF-8 Case & Diacritic Folded Containment

    static func foldedContains(_ needle: String, in haystack: String) -> Bool {
        guard !needle.isEmpty, !haystack.isEmpty else { return false }
        var nCopy = needle
        var hCopy = haystack
        return nCopy.withUTF8 { nBuf in
            hCopy.withUTF8 { hBuf in
                utf8FoldedContains(needle: nBuf, in: hBuf)
            }
        }
    }

    /// File-URL variant of `foldedContains`: for path lines (`/…`, `~/…`, `file://…`) checks only
    /// the last path component (filename), ignoring parent directory paths so unquoted 1-char ASCII
    /// tokens (e.g. `a` in `image finder a png`) do not match `/Users/example/Downloads/b9999.png`.
    /// Non-path lines (bare filenames, OCR text) are still checked in full.
    static func foldedFileTextContains(_ needle: String, in haystack: String) -> Bool {
        guard !needle.isEmpty, !haystack.isEmpty else { return false }
        var nCopy = needle
        var hCopy = haystack
        return nCopy.withUTF8 { nBuf in
            hCopy.withUTF8 { hBuf in
                utf8FoldedFileTextContains(needle: nBuf, in: hBuf)
            }
        }
    }

    static func utf8FoldedFileTextContains(
        needle: UnsafeBufferPointer<UInt8>,
        in haystack: UnsafeBufferPointer<UInt8>
    ) -> Bool {
        let nCount = needle.count
        let hCount = haystack.count
        guard nCount > 0, hCount > 0 else { return false }

        var lineStart = 0
        while lineStart < hCount {
            var lineEnd = lineStart
            while lineEnd < hCount {
                let b = haystack[lineEnd]
                if b == 0x0A || b == 0x0D { break }
                lineEnd += 1
            }

            var start = lineStart
            var end = lineEnd
            while start < end && isASCIIInlineWhitespace(haystack[start]) { start += 1 }
            while end > start && isASCIIInlineWhitespace(haystack[end - 1]) { end -= 1 }

            if start < end {
                let len = end - start
                let isSlashPath = haystack[start] == 0x2F
                let isTildePath = len >= 2 && haystack[start] == 0x7E && haystack[start + 1] == 0x2F
                let isFileURL = len >= 7
                    && haystack[start] == 0x66 && haystack[start + 1] == 0x69
                    && haystack[start + 2] == 0x6C && haystack[start + 3] == 0x65
                    && haystack[start + 4] == 0x3A && haystack[start + 5] == 0x2F
                    && haystack[start + 6] == 0x2F

                if isSlashPath || isTildePath || isFileURL {
                    let pathStart = isFileURL ? (start + 7) : start
                    var nameEnd = end
                    while nameEnd > pathStart && haystack[nameEnd - 1] == 0x2F {
                        nameEnd -= 1
                    }
                    if nameEnd > pathStart {
                        var nameStart = nameEnd
                        while nameStart > pathStart && haystack[nameStart - 1] != 0x2F {
                            nameStart -= 1
                        }
                        if nameStart < nameEnd {
                            let nameSlice = UnsafeBufferPointer(rebasing: haystack[nameStart..<nameEnd])
                            if isFileURL && sliceContainsPercent(nameSlice) {
                                let rawName = String(decoding: nameSlice, as: UTF8.self)
                                let decodedName = rawName.removingPercentEncoding ?? rawName
                                let needleStr = String(decoding: needle, as: UTF8.self)
                                if foldedContains(needleStr, in: decodedName) {
                                    return true
                                }
                            } else if utf8FoldedContains(needle: needle, in: nameSlice) {
                                return true
                            }
                        }
                    }
                } else {
                    let lineSlice = UnsafeBufferPointer(rebasing: haystack[start..<end])
                    if utf8FoldedContains(needle: needle, in: lineSlice) {
                        return true
                    }
                }
            }

            lineStart = lineEnd + 1
            if lineEnd < hCount && haystack[lineEnd] == 0x0D && lineStart < hCount && haystack[lineStart] == 0x0A {
                lineStart += 1
            }
        }
        return false
    }

    @inline(__always)
    private static func isASCIIInlineWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0B || byte == 0x0C
    }

    @inline(__always)
    private static func sliceContainsPercent(_ slice: UnsafeBufferPointer<UInt8>) -> Bool {
        for idx in 0..<slice.count where slice[idx] == 0x25 {
            return true
        }
        return false
    }

    /// Case- and diacritic-insensitive containment over raw UTF-8 byte buffers.
    /// Avoids Swift/Foundation String allocations on pure ASCII and CJK inputs,
    /// falling back to Foundation only when foldable Latin/Cyrillic/Greek/kana bytes appear.
    static func utf8FoldedContains(
        needle: UnsafeBufferPointer<UInt8>,
        in haystack: UnsafeBufferPointer<UInt8>
    ) -> Bool {
        let nCount = needle.count
        let hCount = haystack.count
        guard nCount > 0, hCount > 0 else { return false }

        var needleHasASCII = false
        var needleHasNonASCII = false
        var needleNeedsUnicodeFold = false
        for idx in 0..<nCount {
            let byte = needle[idx]
            if byte < 128 {
                needleHasASCII = true
            } else {
                needleHasNonASCII = true
                if isFoldableUnicodeLeadByte(byte, includeKana: true) {
                    needleNeedsUnicodeFold = true
                }
            }
        }

        if !needleHasNonASCII {
            var hayHasFoldable = false
            if hCount >= nCount {
                if rawASCIICaseInsensitiveContains(needle: needle, in: haystack, hayHasFoldable: &hayHasFoldable) {
                    return true
                }
            } else {
                for idx in 0..<hCount {
                    let byte = haystack[idx]
                    if byte >= 128 && isFoldableUnicodeLeadByte(byte, includeKana: false) {
                        hayHasFoldable = true
                        break
                    }
                }
            }
            guard hayHasFoldable else { return false }
        } else {
            if hCount >= nCount && rawUTF8CaseInsensitiveContains(needle: needle, in: haystack) {
                return true
            }
            if !needleNeedsUnicodeFold {
                // In mixed text the accent may be only in the haystack, e.g. 中文cafe店 vs 中文café店.
                guard needleHasASCII,
                      haystack.contains(where: { isFoldableUnicodeLeadByte($0, includeKana: false) }) else {
                    return false
                }
            }
        }

        let needleStr = String(decoding: needle, as: UTF8.self)
        let hayStr = String(decoding: haystack, as: UTF8.self)
        return (hayStr as NSString).range(
            of: needleStr,
            options: [.caseInsensitive, .diacriticInsensitive]
        ).location != NSNotFound
    }

    /// Single-pass ASCII case-insensitive substring scan that simultaneously detects foldable
    /// Unicode bytes so non-matching ASCII/CJK rows read haystack memory only once.
    private static func rawASCIICaseInsensitiveContains(
        needle: UnsafeBufferPointer<UInt8>,
        in haystack: UnsafeBufferPointer<UInt8>,
        hayHasFoldable: inout Bool
    ) -> Bool {
        let nCount = needle.count
        let hCount = haystack.count
        guard nCount > 0, hCount >= nCount else { return false }

        if nCount == 1 {
            let target = lowerASCIIByte(needle[0])
            for idx in 0..<hCount {
                let byte = haystack[idx]
                if lowerASCIIByte(byte) == target { return true }
                if byte >= 128 && !hayHasFoldable && isFoldableUnicodeLeadByte(byte, includeKana: false) {
                    hayHasFoldable = true
                }
            }
            return false
        }

        if nCount <= 16 {
            let first = lowerASCIIByte(needle[0])
            let lastIdx = nCount - 1
            let last = lowerASCIIByte(needle[lastIdx])
            let limit = hCount - nCount
            var start = 0
            while start <= limit {
                let byte = haystack[start]
                if byte >= 128 {
                    if !hayHasFoldable && isFoldableUnicodeLeadByte(byte, includeKana: false) {
                        hayHasFoldable = true
                    }
                    start += 1
                    continue
                }
                if lowerASCIIByte(byte) == first && lowerASCIIByte(haystack[start + lastIdx]) == last {
                    var matched = true
                    var offset = 1
                    while offset < lastIdx {
                        if lowerASCIIByte(haystack[start + offset]) != lowerASCIIByte(needle[offset]) {
                            matched = false
                            break
                        }
                        offset += 1
                    }
                    if matched { return true }
                }
                start += 1
            }
            if !hayHasFoldable {
                for idx in (limit + 1)..<hCount {
                    let byte = haystack[idx]
                    if byte >= 128 && isFoldableUnicodeLeadByte(byte, includeKana: false) {
                        hayHasFoldable = true
                        break
                    }
                }
            }
            return false
        }

        var loweredPattern = [UInt8](repeating: 0, count: nCount)
        for idx in 0..<nCount {
            loweredPattern[idx] = lowerASCIIByte(needle[idx])
        }
        let table = kmpTable(loweredPattern)
        var matched = 0
        for idx in 0..<hCount {
            let raw = haystack[idx]
            if raw >= 128 && !hayHasFoldable && isFoldableUnicodeLeadByte(raw, includeKana: false) {
                hayHasFoldable = true
            }
            let byte = lowerASCIIByte(raw)
            while matched > 0 && byte != loweredPattern[matched] {
                matched = table[matched - 1]
            }
            if byte == loweredPattern[matched] {
                matched += 1
                if matched == nCount { return true }
            }
        }
        return false
    }

    @inline(__always)
    static func isFoldableUnicodeLeadByte(_ byte: UInt8, includeKana: Bool) -> Bool {
        // 0xC2..0xDF: 2-byte UTF-8 (Latin-1/Ext-A/B, Combining Diacritics, Greek, Cyrillic, ...)
        // 0xE1: Latin Extended Additional (Vietnamese, etc.) & Greek Extended
        // 0xE2: Letterlike symbols, including the Kelvin and Angstrom signs
        // 0xEF: Fullwidth/Halfwidth ASCII & presentation ligatures
        // 0xE3 (needle-only): Japanese Hiragana/Katakana dakuten folding
        (byte >= 0xC2 && byte <= 0xDF) || byte == 0xE1 || byte == 0xE2 || byte == 0xEF || (includeKana && byte == 0xE3)
    }

    @inline(__always)
    private static func lowerASCIIByte(_ byte: UInt8) -> UInt8 {
        (byte >= 65 && byte <= 90) ? (byte &+ 32) : byte
    }

    private static func rawUTF8CaseInsensitiveContains(
        needle: UnsafeBufferPointer<UInt8>,
        in haystack: UnsafeBufferPointer<UInt8>
    ) -> Bool {
        let nCount = needle.count
        let hCount = haystack.count
        guard nCount > 0, hCount >= nCount else { return false }

        if nCount == 1 {
            let target = lowerASCIIByte(needle[0])
            for idx in 0..<hCount where lowerASCIIByte(haystack[idx]) == target {
                return true
            }
            return false
        }

        if nCount <= 16 {
            let first = lowerASCIIByte(needle[0])
            let lastIdx = nCount - 1
            let last = lowerASCIIByte(needle[lastIdx])
            let limit = hCount - nCount
            var start = 0
            while start <= limit {
                if lowerASCIIByte(haystack[start]) == first && lowerASCIIByte(haystack[start + lastIdx]) == last {
                    var matched = true
                    var offset = 1
                    while offset < lastIdx {
                        if lowerASCIIByte(haystack[start + offset]) != lowerASCIIByte(needle[offset]) {
                            matched = false
                            break
                        }
                        offset += 1
                    }
                    if matched { return true }
                }
                start += 1
            }
            return false
        }

        var loweredPattern = [UInt8](repeating: 0, count: nCount)
        for idx in 0..<nCount {
            loweredPattern[idx] = lowerASCIIByte(needle[idx])
        }
        let table = kmpTable(loweredPattern)
        var matched = 0
        for idx in 0..<hCount {
            let byte = lowerASCIIByte(haystack[idx])
            while matched > 0 && byte != loweredPattern[matched] {
                matched = table[matched - 1]
            }
            if byte == loweredPattern[matched] {
                matched += 1
                if matched == nCount { return true }
            }
        }
        return false
    }

    static func loweredASCIIBytes(_ text: String) -> [UInt8]? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.underestimatedCount)
        for byte in text.utf8 {
            guard FuseSearch.isByteSearchCharacter(byte) else { return nil }
            bytes.append((byte >= 65 && byte <= 90) ? (byte &+ 32) : byte)
        }
        return bytes
    }

    static func kmpTable(_ pattern: [UInt8]) -> [Int] {
        var table = [Int](repeating: 0, count: pattern.count)
        var matched = 0
        for index in pattern.indices.dropFirst() {
            while matched > 0 && pattern[index] != pattern[matched] {
                matched = table[matched - 1]
            }
            if pattern[index] == pattern[matched] {
                matched += 1
            }
            table[index] = matched
        }
        return table
    }
}
