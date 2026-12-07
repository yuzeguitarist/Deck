// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Estimates how many tokens a model counts, without its tokenizer. Rather a little too many than too
/// few: a chat shortened early still works, one sent too long does not.
nonisolated enum AITokenEstimator {
    static func estimateTokenCount(for text: String) -> Int {
        var tokens = 0.0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x30...0x39: tokens += 0.4 // digits
            case 0x41...0x5A, 0x61...0x7A: tokens += 0.24 // letters
            case 0..<0x21: tokens += 0.1 // spaces belong to the word after them
            case 0x21..<0x80: tokens += 0.5 // punctuation
            case _ where isCJK(scalar): tokens += 0.9
            default: tokens += 0.5
            }
        }
        return Int(tokens.rounded(.up))
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x2FDF,
             0x3040...0x30FF,
             0x31F0...0x31FF,
             0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xAC00...0xD7AF,
             0xF900...0xFAFF,
             0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }
}
