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

    /// Robust, overflow-safe extraction using ASCII digits only:
    /// - Works for: "v1.2.3", "V1.2.3", "V.1.2.3.", "release-1.2.3-beta", "1.2"
    /// - Rejects any numeric component that would overflow `Int` instead of trapping (REL-07).
    /// - If only "1.2" is found, patch defaults to 0.
    static func extract(from any: String) -> SemVer? {
        let s = any.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        let bytes = Array(s.utf8)
        var i = 0

        func asciiDigit(_ byte: UInt8) -> Int? {
            guard byte >= 48, byte <= 57 else { return nil }
            return Int(byte - 48)
        }

        func readNumber(from idx: inout Int) -> Int? {
            var value = 0
            var hasDigit = false
            while idx < bytes.count, let digit = asciiDigit(bytes[idx]) {
                hasDigit = true
                let (scaled, mulOverflow) = value.multipliedReportingOverflow(by: 10)
                guard !mulOverflow else { return nil }
                let (next, addOverflow) = scaled.addingReportingOverflow(digit)
                guard !addOverflow else { return nil }
                value = next
                idx += 1
            }
            return hasDigit ? value : nil
        }

        func skipVersionToken(from idx: inout Int) {
            while idx < bytes.count, asciiDigit(bytes[idx]) != nil || bytes[idx] == 46 {
                idx += 1
            }
        }

        while i < bytes.count {
            guard asciiDigit(bytes[i]) != nil else {
                i += 1
                continue
            }

            var j = i
            guard let major = readNumber(from: &j) else {
                // Skip the entire dotted numeric token so ".0.0" after an overflowing major is not parsed.
                skipVersionToken(from: &i)
                continue
            }
            guard j < bytes.count, bytes[j] == 46 /* '.' */ else {
                i = j
                continue
            }
            j += 1
            guard j < bytes.count, asciiDigit(bytes[j]) != nil else {
                i = j
                continue
            }
            guard let minor = readNumber(from: &j) else {
                skipVersionToken(from: &i)
                continue
            }

            var patch = 0
            if j < bytes.count, bytes[j] == 46 /* '.' */ {
                j += 1
                if j < bytes.count, asciiDigit(bytes[j]) != nil {
                    guard let p = readNumber(from: &j) else {
                        skipVersionToken(from: &i)
                        continue
                    }
                    patch = p
                }
            }

            return SemVer(major, minor, patch)
        }

        return nil
    }
}
