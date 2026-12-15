// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Compression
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

    static func unpack(_ packed: Data, maxLength: Int) -> Data? {
        var reader = ByteReader(packed)
        guard maxLength >= 0, let flag = try? reader.byte(), let body = try? reader.bytes() else { return nil }
        switch flag {
        case 0: return body.count <= maxLength ? body : nil
        case 1: return decompress(body, maxLength: maxLength)
        default: return nil
        }
    }

    /// Streams LZFSE decompression with a hard output cap and strict end-of-stream framing.
    /// Apple's `libcompression` consumes trailing bytes past `bvx$` when passed all input at once, so
    /// we verify the 4-byte `bvx$` trailer and drain the prefix without reaching END before feeding it.
    private static func decompress(_ body: Data, maxLength: Int) -> Data? {
        let endMarker: [UInt8] = [0x62, 0x76, 0x78, 0x24] // "bvx$"
        guard body.count >= 4, body.suffix(4).elementsEqual(endMarker) else { return nil }
        let chunkSize = min(max(maxLength, 1), 64 * 1024)
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var output = Data()
        return body.withUnsafeBytes { raw -> Data? in
            guard let srcBase = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return buffer.withUnsafeMutableBufferPointer { dst -> Data? in
                guard let dstBase = dst.baseAddress else { return nil }
                var stream = compression_stream(
                    dst_ptr: dstBase, dst_size: chunkSize, src_ptr: srcBase, src_size: 0, state: nil)
                guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZFSE) == COMPRESSION_STATUS_OK else {
                    return nil
                }
                defer { compression_stream_destroy(&stream) }
                // Re-bind pointers after compression_stream_init, which resets stream fields.
                let prefixLength = raw.count - 4
                stream.src_ptr = srcBase
                stream.src_size = prefixLength
                while true {
                    stream.dst_ptr = dstBase
                    stream.dst_size = chunkSize
                    let remainingBefore = stream.src_size
                    let status = compression_stream_process(&stream, 0)
                    let produced = chunkSize - stream.dst_size
                    if produced > 0 {
                        guard produced <= maxLength - output.count else { return nil }
                        output.append(dstBase, count: produced)
                    }
                    switch status {
                    case COMPRESSION_STATUS_OK:
                        if stream.src_size == 0 && produced == 0 { break }
                        guard produced > 0 || stream.src_size < remainingBefore else { return nil }
                        continue
                    default:
                        // Reached END early (trailing bytes after an earlier `bvx$`) or decode error.
                        return nil
                    }
                    break
                }
                stream.src_ptr = srcBase.advanced(by: prefixLength)
                stream.src_size = 4
                while true {
                    stream.dst_ptr = dstBase
                    stream.dst_size = chunkSize
                    let remainingBefore = stream.src_size
                    let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    let produced = chunkSize - stream.dst_size
                    if produced > 0 {
                        guard produced <= maxLength - output.count else { return nil }
                        output.append(dstBase, count: produced)
                    }
                    switch status {
                    case COMPRESSION_STATUS_END:
                        return stream.src_size == 0 ? output : nil
                    case COMPRESSION_STATUS_OK:
                        guard produced > 0 || stream.src_size < remainingBefore else { return nil }
                    default:
                        return nil
                    }
                }
            }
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
