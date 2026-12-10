// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("Clipboard privacy filters, BIN detection, and capture commit guards")
struct ClipboardSecurityTests {
    private static func makeLuhnValidCard(prefix: String, length: Int = 16) -> String {
        var digits = prefix.compactMap(\.wholeNumberValue)
        while digits.count < length - 1 {
            digits.append((digits.count * 3 + 1) % 10)
        }
        // Append check digit making Luhn sum divisible by 10.
        for check in 0...9 {
            var candidate = digits
            candidate.append(check)
            if SensitiveContentDetector.passesLuhnCheck(candidate) {
                return candidate.map(String.init).joined()
            }
        }
        fatalError("Every prefix has a valid Luhn check digit")
    }

    @Test("Mastercard 2-series, Discover 644-649, and JCB 3528-3589 BIN ranges are recognized (CL-03)")
    func bankCardIINRangesRecognized() {
        let validPrefixes = [
            "411111", "510510", "551234",
            "222100", "245678", "272099", // Mastercard 2-series (2221-2720)
            "341234", "378282",           // AmEx (15-digit)
            "622126",                     // UnionPay
            "601111", "644000", "649999", "650000", // Discover
            "352800", "358999"            // JCB
        ]
        for prefix in validPrefixes {
            let length = (prefix.hasPrefix("34") || prefix.hasPrefix("37")) ? 15 : 16
            let card = Self.makeLuhnValidCard(prefix: prefix, length: length)
            #expect(SensitiveContentDetector.isBankCardNumber(card), "Expected valid card for prefix \(prefix)")
            let spaced = stride(from: 0, to: card.count, by: 4).map { idx -> String in
                let start = card.index(card.startIndex, offsetBy: idx)
                let end = card.index(start, offsetBy: min(4, card.count - idx))
                return String(card[start..<end])
            }.joined(separator: "-")
            #expect(SensitiveContentDetector.isBankCardNumber(spaced), "Expected formatted card for prefix \(prefix)")
        }

        // Out-of-range prefixes (even when Luhn-valid!) must NOT match.
        let invalidPrefixes = ["222099", "272100", "352799", "359000", "643999", "650", "123456"]
        for prefix in invalidPrefixes where prefix != "650" {
            let card = Self.makeLuhnValidCard(prefix: prefix, length: 16)
            #expect(!SensitiveContentDetector.isBankCardNumber(card), "Unexpected match for invalid prefix \(prefix)")
        }
    }

    @Test("Property test: 4 privacy toggles are genuinely independent across all 256 combinations (CL-04)")
    func privacyTogglesAreIndependentExhaustive() {
        for mask in 0..<256 {
            let settings = SensitiveContentDetector.PrivacySettings(
                ignoreSensitiveContent: (mask & 1) != 0,
                smartWindowTitleDetection: (mask & 2) != 0,
                ignoreBankCardNumbers: (mask & 4) != 0,
                ignoreIdentityNumbers: (mask & 8) != 0
            )
            let signals = SensitiveContentDetector.CaptureSignals(
                hasSensitiveMarker: (mask & 16) != 0,
                hasSensitiveWindowTitle: (mask & 32) != 0,
                isBankCardNumber: (mask & 64) != 0,
                hasIdentityNumber: (mask & 128) != 0
            )
            let expected =
                (settings.ignoreSensitiveContent && signals.hasSensitiveMarker) ||
                (settings.smartWindowTitleDetection && signals.hasSensitiveWindowTitle) ||
                (settings.ignoreBankCardNumbers && signals.isBankCardNumber) ||
                (settings.ignoreIdentityNumbers && signals.hasIdentityNumber)
            #expect(SensitiveContentDetector.shouldIgnore(settings: settings, signals: signals) == expected)
        }
    }

    @Test("Capture commit guard rejects generation drift and paused recording (CL-07)")
    func captureCommitGuardChecksGenerationAndPause() {
        #expect(SensitiveContentDetector.canCommitCapture(expectedChangeCount: 10, currentChangeCount: 10, isPaused: false))
        #expect(!SensitiveContentDetector.canCommitCapture(expectedChangeCount: 10, currentChangeCount: 11, isPaused: false))
        #expect(!SensitiveContentDetector.canCommitCapture(expectedChangeCount: 10, currentChangeCount: 10, isPaused: true))
    }
}
