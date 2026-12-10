// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Compression
import CoreGraphics
import Foundation

/// A decoded picture kept without loss: its pixels exactly as they are in memory, compressed, with what
/// is needed to make the same CGImage again.
nonisolated enum LosslessPicture {
    private static let magic: UInt32 = 0x314B_5444 // "DTK1"

    /// Twelve little-endian words: magic, width, height, bits per component, bits per pixel, bytes per row,
    /// bitmap info, length of the colour space, two reserved, source width and height. Then the colour space
    /// and the compressed pixels.
    private static let headerSize = 12 * 4
    /// Larger pictures are not kept, and a file that claims more is refused before anything is unpacked.
    private static let maximumPixelBytes = 32 << 20
    private static let maximumSpaceLength = 1 << 20

    static func decode(_ contents: Data) -> (image: CGImage, sourceSize: CGSize)? {
        guard contents.count > headerSize else { return nil }
        var fields = [UInt32](repeating: 0, count: 12)
        _ = fields.withUnsafeMutableBytes { contents.copyBytes(to: $0, from: 0..<headerSize) }
        let values = fields.map { UInt32(littleEndian: $0) }
        let spaceLength = Int(values[7])
        guard values[0] == magic, spaceLength <= maximumSpaceLength, contents.count > headerSize + spaceLength else { return nil }
        let width = Int(values[1]), height = Int(values[2]), bytesPerRow = Int(values[5])
        let (pixelBytes, overflows) = bytesPerRow.multipliedReportingOverflow(by: height)
        guard !overflows, width > 0, height > 0, pixelBytes > 0, pixelBytes <= maximumPixelBytes else { return nil }
        let spaceData = contents.subdata(in: headerSize..<headerSize + spaceLength)
        guard let space = colorSpace(from: spaceData),
              let pixels = decompress(contents.subdata(in: headerSize + spaceLength..<contents.count), count: pixelBytes),
              let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(
                  width: width, height: height, bitsPerComponent: Int(values[3]), bitsPerPixel: Int(values[4]),
                  bytesPerRow: bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: values[6]), provider: provider,
                  decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else { return nil }
        return (image, CGSize(width: CGFloat(values[10]), height: CGFloat(values[11])))
    }

    /// Unpacks exactly `count` bytes, and gives nothing for data that holds more or fewer.
    private static func decompress(_ data: Data, count: Int) -> Data? {
        guard !data.isEmpty else { return nil }
        var pixels = Data(count: count + 1)
        let written = pixels.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                compression_decode_buffer(
                    destination.baseAddress!.assumingMemoryBound(to: UInt8.self), count + 1,
                    source.baseAddress!.assumingMemoryBound(to: UInt8.self), source.count, nil, COMPRESSION_LZFSE
                )
            }
        }
        guard written == count else { return nil }
        pixels.count = count
        return pixels
    }

    /// Gives nothing for a picture that `decode` could not make again exactly: one with a decode array, a
    /// rendering intent of its own or without interpolation.
    static func encode(_ image: CGImage, sourceSize: CGSize) -> Data? {
        guard image.decode == nil, image.renderingIntent == .defaultIntent, image.shouldInterpolate,
              image.bytesPerRow * image.height <= maximumPixelBytes,
              let pixels = image.dataProvider?.data as Data?,
              pixels.count >= image.bytesPerRow * image.height,
              let space = image.colorSpace, let spaceData = description(of: space),
              let compressed = try? (pixels.prefix(image.bytesPerRow * image.height) as NSData).compressed(using: .lzfse) as Data else { return nil }
        var fields: [UInt32] = [
            magic, UInt32(image.width), UInt32(image.height), UInt32(image.bitsPerComponent), UInt32(image.bitsPerPixel),
            UInt32(image.bytesPerRow), image.bitmapInfo.rawValue, UInt32(spaceData.count), 0, 0,
            UInt32(max(0, sourceSize.width)), UInt32(max(0, sourceSize.height)),
        ]
        fields = fields.map(\.littleEndian)
        var contents = fields.withUnsafeBytes { Data($0) }
        contents.append(spaceData)
        contents.append(compressed)
        return contents
    }

    /// A colour space is kept by name when it has one, otherwise by its profile.
    private static func description(of space: CGColorSpace) -> Data? {
        if let name = space.name { return Data(("N" + (name as String)).utf8) }
        return space.copyICCData().map { Data("I".utf8) + ($0 as Data) }
    }

    private static func colorSpace(from data: Data) -> CGColorSpace? {
        guard let kind = data.first else { return nil }
        let body = data.dropFirst()
        if kind == UInt8(ascii: "N") { return String(data: body, encoding: .utf8).flatMap { CGColorSpace(name: $0 as CFString) } }
        if kind == UInt8(ascii: "I") { return CGColorSpace(iccData: Data(body) as CFData) }
        return nil
    }
}
