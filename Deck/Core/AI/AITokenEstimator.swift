// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Estimates how many tokens a model counts, without its tokenizer. Rather a little too many than too
/// few: a chat shortened early still works, one sent too long does not.
nonisolated enum AITokenEstimator {
    /// Scaled by 100 (`0.4 -> 40`, `0.24 -> 24`, `0.1 -> 10`, `0.5 -> 50`, `0.9 -> 90`)
    /// so the ASCII fast path uses integer lookup + accumulation and avoids FP rounding drift
    /// while remaining exact for all byte counts.
    private static let asciiWeight: [UInt8] = (0..<128).map { b in
        if b >= 0x30 && b <= 0x39 { return 40 }
        if (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) { return 24 }
        if b < 0x21 { return 10 }
        return 50
    }

    static func estimateTokenCount(for text: String) -> Int {
        let fast: Int? = text.utf8.withContiguousStorageIfAvailable { bytes -> Int? in
            guard let base = bytes.baseAddress else { return 0 }
            let count = bytes.count
            // Fast check for pure ASCII + direct table sum; fall back if any non-ASCII byte appears.
            var totalScaled = 0
            let weights = asciiWeight
            for i in 0..<count {
                let b = base[i]
                if b >= 0x80 { return nil }
                totalScaled &+= Int(weights[Int(b)])
            }
            return (totalScaled &+ 99) / 100
        } ?? nil
        if let fast { return fast }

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
