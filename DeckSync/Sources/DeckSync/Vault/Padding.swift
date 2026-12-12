// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Compresses what is worth it and hides the exact length. With Padmé the length that can
/// be seen has at most twelve per cent of overhead and takes only a few different values.
enum Padding {
    private static let compressionThreshold = 256
    private static let smallest = 128

    /// - Parameter compressing: Off for data that is compressed already, or too large to be held three times.
    static func pack(_ plain: Data, compressing: Bool = true) -> Data {
        var flag: UInt8 = 0
        var body = plain
        if compressing, plain.count >= compressionThreshold,
            let smaller = try? (plain as NSData).compressed(using: .lzfse) as Data,
            smaller.count < plain.count - plain.count / 16
        {
            flag = 1
            body = smaller
        }
        var writer = ByteWriter(capacity: padme(body.count + 11))
        writer.byte(flag)
        writer.bytes(body)
        var packed = writer.data
        let target = padme(packed.count)
        if target > packed.count {
            let oldCount = packed.count
            packed.count = target
            packed.resetBytes(in: oldCount..<target)
        }
        return packed
    }

    static func unpack(_ packed: Data) -> Data? {
        var reader = ByteReader(packed)
        guard let flag = try? reader.byte(), let body = try? reader.bytes() else { return nil }
        switch flag {
        case 0: return body
        case 1: return try? (body as NSData).decompressed(using: .lzfse) as Data
        default: return nil
        }
    }

    static func padme(_ length: Int) -> Int {
        guard length > smallest else { return smallest }
        let exponent = Int.bitWidth - 1 - length.leadingZeroBitCount
        let mantissa = Int.bitWidth - exponent.leadingZeroBitCount
        let mask = (1 << (exponent - mantissa)) - 1
        return (length + mask) & ~mask
    }
}
