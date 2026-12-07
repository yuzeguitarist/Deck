// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Compression
import Foundation

extension StorageMaintenanceService {
    private enum TranscodeError: Error {
        case initFailed
        case processFailed
    }

    /// Streaming file encode/decode using Apple Compression.
    static func transcodeFile(
        source: URL,
        destination: URL,
        operation: compression_stream_operation,
        algorithm: compression_algorithm
    ) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }

        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.removeItem(at: destination)
        }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        let bufferSize = 64 * 1024
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        let srcBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer {
            dstBuffer.deallocate()
            srcBuffer.deallocate()
        }

        var stream = compression_stream(
            dst_ptr: dstBuffer,
            dst_size: bufferSize,
            src_ptr: UnsafePointer(srcBuffer),
            src_size: 0,
            state: nil
        )
        var status = compression_stream_init(&stream, operation, algorithm)
        guard status != COMPRESSION_STATUS_ERROR else { throw TranscodeError.initFailed }
        defer { compression_stream_destroy(&stream) }

        stream.dst_ptr = dstBuffer
        stream.dst_size = bufferSize
        stream.src_ptr = UnsafePointer(srcBuffer)
        stream.src_size = 0

        var done = false
        while !done {
            if stream.src_size == 0 {
                let chunk = try input.read(upToCount: bufferSize) ?? Data()
                if chunk.isEmpty {
                    status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                } else {
                    chunk.copyBytes(to: srcBuffer, count: chunk.count)
                    stream.src_ptr = UnsafePointer(srcBuffer)
                    stream.src_size = chunk.count
                    status = compression_stream_process(&stream, 0)
                }
            } else {
                status = compression_stream_process(&stream, 0)
            }

            switch status {
            case COMPRESSION_STATUS_OK, COMPRESSION_STATUS_END:
                let produced = bufferSize - stream.dst_size
                if produced > 0 {
                    let out = Data(bytes: dstBuffer, count: produced)
                    try output.write(contentsOf: out)
                    stream.dst_ptr = dstBuffer
                    stream.dst_size = bufferSize
                }
                if status == COMPRESSION_STATUS_END {
                    done = true
                }
            default:
                throw TranscodeError.processFailed
            }
        }
    }

    /// Heuristic: skip compressing obviously-incompressible blobs (already-compressed or encrypted).
    static func shouldCompressBlob(at url: URL) -> Bool {
        // Encrypted blobs (.enc) are essentially random.
        if url.pathExtension.lowercased() == "enc" { return false }

        // Cheap magic sniff.
        guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 16)) ?? Data()

        // PNG
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return false }
        // JPEG
        if head.count >= 3, head[0] == 0xFF, head[1] == 0xD8, head[2] == 0xFF { return false }
        // GIF
        if let s = String(data: head.prefix(6), encoding: .ascii), s == "GIF87a" || s == "GIF89a" { return false }
        // PDF
        if let s = String(data: head.prefix(4), encoding: .ascii), s == "%PDF" { return false }
        // ZIP (also covers many container formats)
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return false }
        // WebP (RIFF....WEBP)
        if head.count >= 12,
           let riff = String(data: head.prefix(4), encoding: .ascii), riff == "RIFF",
           let webp = String(data: head[8..<12], encoding: .ascii), webp == "WEBP" {
            return false
        }
        return true
    }
}
