// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Pure, testable sensitive-content and capture-guard policies shared by the app and unit tests
/// (CL-03, CL-04, CL-07).
nonisolated enum SensitiveContentDetector {
    struct PrivacySettings: Sendable {
        let ignoreSensitiveContent: Bool
        let smartWindowTitleDetection: Bool
        let ignoreBankCardNumbers: Bool
        let ignoreIdentityNumbers: Bool
    }

    struct CaptureSignals: Sendable {
        let hasSensitiveMarker: Bool
        let hasSensitiveWindowTitle: Bool
        let isBankCardNumber: Bool
        let hasIdentityNumber: Bool
    }

    /// Evaluates each privacy toggle independently so disabling "Ignore secret content" never
    /// disables window-title, bank-card, or identity-number filtering (CL-04).
    static func shouldIgnore(settings: PrivacySettings, signals: CaptureSignals) -> Bool {
        if settings.ignoreSensitiveContent && signals.hasSensitiveMarker { return true }
        if settings.smartWindowTitleDetection && signals.hasSensitiveWindowTitle { return true }
        if settings.ignoreBankCardNumbers && signals.isBankCardNumber { return true }
        if settings.ignoreIdentityNumbers && signals.hasIdentityNumber { return true }
        return false
    }

    /// A snapshot may commit after another copy, but never across a recording pause.
    static func canCommitCapture(
        pauseGeneration: UInt64,
        currentPauseGeneration: UInt64,
        isPaused: Bool
    ) -> Bool {
        !isPaused && pauseGeneration == currentPauseGeneration
    }

    /// Validates whether `text` represents a payment card number (IIN/BIN + length + Luhn) (CL-03).
    /// Covers Visa (`4`), Mastercard (`51–55`, `2221–2720`), AmEx (`34`, `37`), UnionPay (`62`),
    /// Discover (`6011`, `644–649`, `65`), and JCB (`3528–3589`).
    static func isBankCardNumber(_ text: String) -> Bool {
        // Zero-allocation contiguous UTF-8 fast path: bank card numbers consist solely of
        // ASCII whitespace, digits '0'..'9', space ' ', and hyphen '-'.
        let fast: Bool? = text.utf8.withContiguousStorageIfAvailable { bytes -> Bool? in
            guard let base = bytes.baseAddress else { return false }
            let count = bytes.count
            var start = 0
            var end = count
            while start < end {
                let b = base[start]
                if b == 32 || (b >= 9 && b <= 13) { start &+= 1 }
                else if b >= 0x80 { return nil } // Unicode whitespace edge case
                else { break }
            }
            while end > start {
                let b = base[end &- 1]
                if b == 32 || (b >= 9 && b <= 13) { end &-= 1 }
                else if b >= 0x80 { return nil }
                else { break }
            }
            let span = end &- start
            guard span > 0, span <= 64 else { return false }
            var digits: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                         UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
                (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
            var digitCount = 0
            return withUnsafeMutableBytes(of: &digits) { raw -> Bool in
                let dst = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                var i = start
                while i < end {
                    let b = base[i]
                    if b >= 48 && b <= 57 {
                        if digitCount >= 19 { return false }
                        dst[digitCount] = b &- 48
                        digitCount &+= 1
                    } else if b == 32 || b == 45 {
                        // space or hyphen separator
                    } else {
                        return false
                    }
                    i &+= 1
                }
                guard digitCount >= 13 else { return false }
                let p1 = Int(dst[0])
                let p2 = p1 * 10 + Int(dst[1])
                let p3 = p2 * 10 + Int(dst[2])
                let p4 = p3 * 10 + Int(dst[3])
                let validIIN = (p1 == 4)
                    || (p2 >= 51 && p2 <= 55)
                    || (p4 >= 2221 && p4 <= 2720)
                    || p2 == 34 || p2 == 37
                    || p2 == 62
                    || p4 == 6011 || p2 == 65
                    || (p3 >= 644 && p3 <= 649)
                    || (p4 >= 3528 && p4 <= 3589)
                guard validIIN else { return false }
                var sum = 0
                var doubleNext = false
                var k = digitCount &- 1
                while k >= 0 {
                    let d = Int(dst[k])
                    if doubleNext {
                        let doubled = d &* 2
                        sum &+= doubled > 9 ? doubled &- 9 : doubled
                    } else {
                        sum &+= d
                    }
                    doubleNext.toggle()
                    k &-= 1
                }
                return sum % 10 == 0
            }
        } ?? nil
        if let fast { return fast }

        let trimmed: String
        if text.isContiguousUTF8 {
            trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            let ns = text as NSString
            let nonWhitespace = CharacterSet.whitespacesAndNewlines.inverted
            let first = ns.rangeOfCharacter(from: nonWhitespace)
            guard first.location != NSNotFound else { return false }
            let last = ns.rangeOfCharacter(from: nonWhitespace, options: .backwards)
            let spanLength = (last.location + last.length) - first.location
            guard spanLength <= 256 else { return false }
            trimmed = ns.substring(with: NSRange(location: first.location, length: spanLength))
        }

        guard !trimmed.isEmpty,
              trimmed.index(trimmed.startIndex, offsetBy: 65, limitedBy: trimmed.endIndex) == nil else {
            return false
        }

        var digits: [Int] = []
        digits.reserveCapacity(19)
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if v >= 48 && v <= 57 {
                if digits.count >= 19 { return false }
                digits.append(Int(v - 48))
            } else if v == 32 || v == 45 {
                continue
            } else {
                return false
            }
        }

        guard digits.count >= 13, digits.count <= 19 else { return false }
        guard hasValidCardIIN(digits) else { return false }
        return passesLuhnCheck(digits)
    }

    static func hasValidCardIIN(_ digits: [Int]) -> Bool {
        guard digits.count >= 4 else { return false }
        let p1 = digits[0]
        let p2 = p1 * 10 + digits[1]
        let p3 = p2 * 10 + digits[2]
        let p4 = p3 * 10 + digits[3]

        if p1 == 4 { return true }                       // Visa
        if (51...55).contains(p2) { return true }        // Mastercard 51–55
        if (2221...2720).contains(p4) { return true }    // Mastercard 2221–2720 (2-series)
        if p2 == 34 || p2 == 37 { return true }          // AmEx
        if p2 == 62 { return true }                      // UnionPay
        if p4 == 6011 || p2 == 65 { return true }        // Discover 6011, 65
        if (644...649).contains(p3) { return true }      // Discover 644–649
        if (3528...3589).contains(p4) { return true }    // JCB 3528–3589
        return false
    }

    static func passesLuhnCheck(_ digits: [Int]) -> Bool {
        guard !digits.isEmpty else { return false }
        var sum = 0
        for (offset, digit) in digits.reversed().enumerated() {
            if offset & 1 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }
}
