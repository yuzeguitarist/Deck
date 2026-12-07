// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CryptoKit

extension Data {
    nonisolated var sha256Hex: String {
        SHA256HexDigits.encode(SHA256.hash(data: self))
    }
}

nonisolated enum SHA256HexDigits {
    private static let digits = Array("0123456789abcdef".utf8)

    static func encode(_ digest: SHA256.Digest) -> String {
        var bytes = [UInt8](repeating: 0, count: SHA256.byteCount * 2)
        for (index, byte) in digest.enumerated() {
            bytes[index * 2] = digits[Int(byte >> 4)]
            bytes[index * 2 + 1] = digits[Int(byte & 0x0F)]
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
