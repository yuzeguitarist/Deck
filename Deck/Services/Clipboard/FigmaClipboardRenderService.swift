// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Minimal Figma clipboard inspection pipeline (container parsing only).

import Foundation
import Compression

enum FigmaClipboardParseError: Error {
    case invalidHeader
    case insufficientData
    case invalidSliceLength
}

struct FigmaClipboardContainer {
    let header: String
    let version: UInt32
    let slices: [Data]
}

struct FigmaClipboardInfoRow: Hashable {
    let titleKey: String
    let value: String
}

struct FigmaClipboardInspection {
    let summaryKey: String
    let infoRows: [FigmaClipboardInfoRow]
}

enum FigmaClipboardCompression: String {
    case zlib = "zlib"
    case zstd = "zstd"
    case gzip = "gzip"
    case unknown = "unknown"
}

final class FigmaClipboardRenderService {
    static let shared = FigmaClipboardRenderService()

    private init() {}

    func inspectPayload(for item: ClipboardItem) -> FigmaClipboardInspection {
        guard let payload = item.figmaClipboardPayload else {
            return FigmaClipboardInspection(
                summaryKey: "Figma 复制内容",
                infoRows: []
            )
        }

        let payloadSize = Self.approximateBase64Size(payload.figmaBase64)
        return Self.makeInspection(
            payload: payload,
            payloadSize: payloadSize
        )
    }

    private static func makeInspection(
        payload: FigmaClipboardPayload,
        payloadSize: Int?
    ) -> FigmaClipboardInspection {
        let fileKey = payload.meta?.fileKey ?? Self.extractFileKey(from: payload.sourceURL) ?? "-"
        let pasteIdText = payload.meta?.pasteID.map(String.init) ?? "-"
        let dataType = payload.meta?.dataType ?? "-"
        let nodeId = Self.extractNodeId(from: payload.sourceURL) ?? "-"
        let sourceHost = Self.extractHost(from: payload.sourceURL) ?? "-"
        let payloadBytes = payloadSize.map { Self.formatBytes(Int64($0)) } ?? "-"
        _ = payload.pasteboardTypes

        var infoRows: [FigmaClipboardInfoRow] = []
        infoRows.append(FigmaClipboardInfoRow(titleKey: "文件 Key", value: fileKey))
        infoRows.append(FigmaClipboardInfoRow(titleKey: "节点 ID", value: nodeId))
        infoRows.append(FigmaClipboardInfoRow(titleKey: "数据类型", value: dataType))
        infoRows.append(FigmaClipboardInfoRow(titleKey: "粘贴 ID", value: pasteIdText))
        infoRows.append(FigmaClipboardInfoRow(titleKey: "来源站点", value: sourceHost))
        infoRows.append(FigmaClipboardInfoRow(titleKey: "负载大小", value: payloadBytes))
        let summary = "Figma 复制内容"
        return FigmaClipboardInspection(
            summaryKey: summary,
            infoRows: infoRows
        )
    }

    private static func parseContainer(from data: Data) -> Result<FigmaClipboardContainer, FigmaClipboardParseError> {
        guard let headerInfo = parseHeader(from: data) else {
            return .failure(.invalidHeader)
        }

        var reader = ByteReader(data: data, offset: headerInfo.length)
        guard let version = reader.readUInt32LE() else {
            return .failure(.insufficientData)
        }

        var slices: [Data] = []
        while reader.offset < data.count {
            guard let length = reader.readUInt32LE() else {
                return .failure(.insufficientData)
            }
            guard let slice = reader.readBytes(Int(length)) else {
                return .failure(.invalidSliceLength)
            }
            slices.append(slice)
        }

        return .success(
            FigmaClipboardContainer(
                header: headerInfo.header,
                version: version,
                slices: slices
            )
        )
    }

    private static func parseContainerLenient(from data: Data) -> (container: FigmaClipboardContainer, warning: String?)? {
        guard let headerInfo = parseHeader(from: data) else { return nil }

        var reader = ByteReader(data: data, offset: headerInfo.length)
        guard let version = reader.readUInt32LE() else {
            let container = FigmaClipboardContainer(header: headerInfo.header, version: 0, slices: [])
            return (container, "版本号缺失")
        }

        var slices: [Data] = []
        var warning: String?
        while reader.offset < data.count {
            let remaining = data.count - reader.offset
            if remaining < 4 {
                warning = "尾部不足 4 字节"
                break
            }
            guard let length = reader.readUInt32LE() else {
                warning = "切片长度读取失败"
                break
            }
            let lengthInt = Int(length)
            if lengthInt < 0 || lengthInt > (data.count - reader.offset) {
                warning = "切片长度异常 (\(lengthInt))"
                break
            }
            guard let slice = reader.readBytes(lengthInt) else {
                warning = "切片数据不足 (\(lengthInt))"
                break
            }
            slices.append(slice)
        }

        return (
            FigmaClipboardContainer(
                header: headerInfo.header,
                version: version,
                slices: slices
            ),
            warning
        )
    }

    private static func parseHeader(from data: Data) -> (header: String, length: Int)? {
        let candidates = ["fig-kiwie", "fig-kiwi", "fig-makee", "fig-jam."]
        for header in candidates {
            if data.starts(with: Array(header.utf8)) {
                return (header, header.count)
            }
        }
        return nil
    }

    private static func detectCompression(_ data: Data) -> FigmaClipboardCompression {
        guard data.count >= 2 else { return .unknown }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        if b0 == 0x78 && (b1 == 0x9C || b1 == 0xDA || b1 == 0x01) {
            return .zlib
        }
        if b0 == 0x1F && b1 == 0x8B {
            return .gzip
        }
        if data.count >= 4 {
            let b2 = data[data.startIndex + 2]
            let b3 = data[data.startIndex + 3]
            if b0 == 0x28 && b1 == 0xB5 && b2 == 0x2F && b3 == 0xFD {
                return .zstd
            }
        }
        return .unknown
    }

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    private static func isPNG(_ data: Data) -> Bool {
        guard data.count >= pngSignature.count else { return false }
        return data.prefix(pngSignature.count).elementsEqual(pngSignature)
    }

    private static func extractPreviewImageData(from container: FigmaClipboardContainer) -> Data? {
        for slice in container.slices {
            if isPNG(slice) {
                return slice
            }
            let compression = detectCompression(slice)
            switch compression {
            case .zlib:
                if let decompressed = decompressZlib(slice), isPNG(decompressed) {
                    return decompressed
                }
            case .zstd:
                if case .success(let data) = ZstdDynamic.shared.decompress(slice),
                   isPNG(data) {
                    return data
                }
            case .gzip:
                if let decompressed = decompressZlib(slice), isPNG(decompressed) {
                    return decompressed
                }
            default:
                continue
            }
        }
        return nil
    }

    private static func decompressZlib(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }

        let placeholderDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        let placeholderSrcMutable = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        let placeholderSrc = UnsafePointer<UInt8>(placeholderSrcMutable)
        var stream = compression_stream(
            dst_ptr: placeholderDst,
            dst_size: 0,
            src_ptr: placeholderSrc,
            src_size: 0,
            state: nil
        )
        defer {
            placeholderDst.deallocate()
            placeholderSrcMutable.deallocate()
            compression_stream_destroy(&stream)
        }

        var status = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard status != COMPRESSION_STATUS_ERROR else { return nil }

        var output = Data()
        output.reserveCapacity(min(data.count * 4, 8 * 1024 * 1024))

        let bufferSize = 64 * 1024
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { dstBuffer.deallocate() }

        var didError = false
        data.withUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) -> Void in
            guard let srcBase = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                didError = true
                return
            }
            stream.src_ptr = srcBase
            stream.src_size = rawBuffer.count

            repeat {
                stream.dst_ptr = dstBuffer
                stream.dst_size = bufferSize

                status = compression_stream_process(&stream, 0)
                let produced = bufferSize - stream.dst_size
                if produced > 0 {
                    output.append(dstBuffer, count: produced)
                }

                if status == COMPRESSION_STATUS_END {
                    break
                }
                if status == COMPRESSION_STATUS_ERROR {
                    didError = true
                    break
                }
            } while status == COMPRESSION_STATUS_OK
        }

        return didError ? nil : output
    }

    private static func compressionSummary(for container: FigmaClipboardContainer) -> String {
        let counts = container.slices.reduce(into: [FigmaClipboardCompression: Int]()) { result, slice in
            let compression = detectCompression(slice)
            result[compression, default: 0] += 1
        }
        let parts = counts
            .sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.key.rawValue) \($0.value)" }
        if parts.isEmpty {
            return "\(container.slices.count)"
        }
        return "\(container.slices.count) (\(parts.joined(separator: ", ")))"
    }

    private static func extractNodeId(from url: String?) -> String? {
        guard let url, let components = URLComponents(string: url) else { return nil }
        return components.queryItems?.first(where: { $0.name == "node-id" })?.value
    }

    private static func extractFileKey(from url: String?) -> String? {
        guard let url, let components = URLComponents(string: url) else { return nil }
        let pathParts = components.path.split(separator: "/").map(String.init)
        if let fileIndex = pathParts.firstIndex(of: "file"), fileIndex + 1 < pathParts.count {
            return pathParts[fileIndex + 1]
        }
        return nil
    }

    private static func extractHost(from url: String?) -> String? {
        guard let url, let components = URLComponents(string: url) else { return nil }
        return components.host
    }

    private static func formatBytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: value)
    }

    private static func approximateBase64Size(_ base64: String) -> Int? {
        var length = 0
        var padding = 0
        for scalar in base64.unicodeScalars {
            if scalar.properties.isWhitespace { continue }
            length += 1
            if scalar == "=" { padding += 1 }
        }
        guard length > 0 else { return nil }
        let estimated = (length * 3 / 4) - padding
        return max(0, estimated)
    }
}

private struct ByteReader {
    let data: Data
    var offset: Int

    mutating func readUInt32LE() -> UInt32? {
        guard let bytes = readBytes(4) else { return nil }
        let b = [UInt8](bytes)
        guard b.count == 4 else { return nil }
        return UInt32(b[0])
            | (UInt32(b[1]) << 8)
            | (UInt32(b[2]) << 16)
            | (UInt32(b[3]) << 24)
    }

    mutating func readBytes(_ count: Int) -> Data? {
        let end = offset + count
        guard end <= data.count else { return nil }
        let slice = data[offset..<end]
        offset = end
        return slice
    }
}
