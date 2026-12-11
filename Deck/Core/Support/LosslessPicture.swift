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
        return contents.withUnsafeBytes { raw -> (image: CGImage, sourceSize: CGSize)? in
            guard let base = raw.baseAddress else { return nil }
            @inline(__always) func word(_ index: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: index &* 4, as: UInt32.self))
            }
            let magicWord = word(0)
            let spaceLength = Int(word(7))
            guard magicWord == magic, spaceLength <= maximumSpaceLength, contents.count > headerSize + spaceLength else { return nil }
            let width = Int(word(1)), height = Int(word(2)), bytesPerRow = Int(word(5))
            let (pixelBytes, overflows) = bytesPerRow.multipliedReportingOverflow(by: height)
            guard !overflows, width > 0, height > 0, pixelBytes > 0, pixelBytes <= maximumPixelBytes else { return nil }
            let spaceBuf = UnsafeRawBufferPointer(start: base + headerSize, count: spaceLength)
            let compOffset = headerSize + spaceLength
            let compCount = contents.count - compOffset
            guard let space = colorSpace(from: spaceBuf),
                  let pixels = decompress(
                      source: (base + compOffset).assumingMemoryBound(to: UInt8.self),
                      sourceCount: compCount,
                      expectedCount: pixelBytes
                  ),
                  let provider = CGDataProvider(data: pixels as CFData),
                  let image = CGImage(
                      width: width, height: height, bitsPerComponent: Int(word(3)), bitsPerPixel: Int(word(4)),
                      bytesPerRow: bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: word(6)), provider: provider,
                      decode: nil, shouldInterpolate: true, intent: .defaultIntent
                  ) else { return nil }
            return (image, CGSize(width: CGFloat(word(10)), height: CGFloat(word(11))))
        }
    }

    /// Unpacks exactly `expectedCount` bytes into an uninitialized buffer (skipping zero-fill),
    /// and returns nil when the stream decodes to more or fewer bytes.
    private static func decompress(source: UnsafePointer<UInt8>, sourceCount: Int, expectedCount: Int) -> Data? {
        guard sourceCount > 0 else { return nil }
        let capacity = expectedCount + 1
        let dst = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 64)
        let written = compression_decode_buffer(
            dst.assumingMemoryBound(to: UInt8.self), capacity,
            source, sourceCount, nil, COMPRESSION_LZFSE
        )
        guard written == expectedCount else {
            dst.deallocate()
            return nil
        }
        return Data(bytesNoCopy: dst, count: expectedCount, deallocator: .custom { ptr, _ in ptr.deallocate() })
    }

    /// Gives nothing for a picture that `decode` could not make again exactly: one with a decode array, a
    /// rendering intent of its own or without interpolation.
    static func encode(_ image: CGImage, sourceSize: CGSize) -> Data? {
        let pixelByteCount = image.bytesPerRow * image.height
        guard image.decode == nil, image.renderingIntent == .defaultIntent, image.shouldInterpolate,
              pixelByteCount > 0, pixelByteCount <= maximumPixelBytes,
              let pixels = image.dataProvider?.data as Data?,
              pixels.count >= pixelByteCount,
              let space = image.colorSpace, let spaceData = description(of: space),
              let compressed = try? (pixels.prefix(pixelByteCount) as NSData).compressed(using: .lzfse) as Data else { return nil }
        var contents = Data(capacity: headerSize + spaceData.count + compressed.count)
        let headerWords: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (
            magic.littleEndian, UInt32(image.width).littleEndian, UInt32(image.height).littleEndian,
            UInt32(image.bitsPerComponent).littleEndian, UInt32(image.bitsPerPixel).littleEndian,
            UInt32(image.bytesPerRow).littleEndian, image.bitmapInfo.rawValue.littleEndian,
            UInt32(spaceData.count).littleEndian, 0, 0,
            UInt32(max(0, sourceSize.width)).littleEndian, UInt32(max(0, sourceSize.height)).littleEndian
        )
        withUnsafeBytes(of: headerWords) { contents.append(contentsOf: $0) }
        contents.append(spaceData)
        contents.append(compressed)
        return contents
    }

    /// A colour space is kept by name when it has one, otherwise by its profile.
    private static func description(of space: CGColorSpace) -> Data? {
        if let name = space.name { return Data(("N" + (name as String)).utf8) }
        return space.copyICCData().map { Data("I".utf8) + ($0 as Data) }
    }

    private static let cachedSRGB = CGColorSpace(name: CGColorSpace.sRGB)
    private static let cachedDisplayP3 = CGColorSpace(name: CGColorSpace.displayP3)
    private static let cachedExtendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB)
    private static let cachedGenericGray = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)

    private static func colorSpace(from data: UnsafeRawBufferPointer) -> CGColorSpace? {
        guard data.count >= 2, let base = data.baseAddress else { return nil }
        let kind = data[0]
        let bodyPtr = base + 1
        let bodyCount = data.count - 1
        if kind == UInt8(ascii: "N") {
            let bytes = UnsafeBufferPointer(start: bodyPtr.assumingMemoryBound(to: UInt8.self), count: bodyCount)
            if bodyCount == 17 && memcmp(bodyPtr, "kCGColorSpaceSRGB", 17) == 0 { return cachedSRGB }
            if bodyCount == 22 && memcmp(bodyPtr, "kCGColorSpaceDisplayP3", 22) == 0 { return cachedDisplayP3 }
            if bodyCount == 25 && memcmp(bodyPtr, "kCGColorSpaceExtendedSRGB", 25) == 0 { return cachedExtendedSRGB }
            if bodyCount == 32 && memcmp(bodyPtr, "kCGColorSpaceGenericGrayGamma2_2", 32) == 0 { return cachedGenericGray }
            let name = String(decoding: bytes, as: UTF8.self)
            return CGColorSpace(name: name as CFString)
        }
        if kind == UInt8(ascii: "I") {
            return CGColorSpace(iccData: Data(bytes: bodyPtr, count: bodyCount) as CFData)
        }
        return nil
    }
}
