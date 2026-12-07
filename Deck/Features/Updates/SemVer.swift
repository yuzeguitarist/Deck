// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct SemVer: Comparable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
    }

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    /// Robust extraction:
    /// - Works for: "v1.2.3", "V1.2.3", "V.1.2.3.", "release-1.2.3-beta", "1.2"
    /// - If only "1.2" is found, patch defaults to 0.
    static func extract(from any: String) -> SemVer? {
        let s = any.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        let chars = Array(s)
        var i = 0

        func readNumber(from idx: inout Int) -> Int? {
            var value = 0
            var hasDigit = false
            while idx < chars.count, let digit = chars[idx].wholeNumberValue {
                hasDigit = true
                value = value * 10 + digit
                idx += 1
            }
            return hasDigit ? value : nil
        }

        while i < chars.count {
            if chars[i].wholeNumberValue == nil {
                i += 1
                continue
            }

            var j = i
            guard let major = readNumber(from: &j) else { i += 1; continue }
            guard j < chars.count, chars[j] == "." else { i += 1; continue }
            j += 1
            guard j < chars.count, chars[j].wholeNumberValue != nil else { i += 1; continue }
            guard let minor = readNumber(from: &j) else { i += 1; continue }

            var patch = 0
            if j < chars.count, chars[j] == "." {
                j += 1
                if j < chars.count, chars[j].wholeNumberValue != nil, let p = readNumber(from: &j) {
                    patch = p
                } else {
                    // "1.2." -> treat patch=0
                    patch = 0
                }
            }

            return SemVer(major, minor, patch)
        }

        return nil
    }
}
