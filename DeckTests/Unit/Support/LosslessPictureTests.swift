import CoreGraphics
import Foundation
import ImageIO
import Testing

/// Card pictures kept on disk must come back exactly as they were decoded.
@Suite("Lossless pictures")
struct LosslessPictureTests {
    private static func picture(width: Int, height: Int, space: CGColorSpace, bitsPerComponent: Int, info: UInt32, seed: UInt64) throws -> CGImage {
        let components = space.numberOfComponents + (info & CGBitmapInfo.alphaInfoMask.rawValue == CGImageAlphaInfo.none.rawValue ? 0 : 1)
        let bytesPerRow = (width * components * bitsPerComponent / 8 + 15) / 16 * 16
        // The context owns its memory, so it outlives every use below.
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: bitsPerComponent, bytesPerRow: bytesPerRow,
            space: space, bitmapInfo: info
        ))
        let count = context.bytesPerRow * height
        let bytes = try #require(context.data).bindMemory(to: UInt8.self, capacity: count)
        var state = seed
        for index in 0..<count {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            bytes[index] = UInt8(truncatingIfNeeded: state >> 56)
        }
        // Drawing makes premultiplied values consistent.
        context.setFillColor(CGColor(gray: 0.5, alpha: 0.5))
        context.fill(CGRect(x: 0, y: 0, width: width / 3, height: height / 2))
        return try #require(context.makeImage())
    }

    private static func pixels(_ image: CGImage) throws -> Data {
        try #require(image.dataProvider?.data as Data?)
    }

    @Test("Pixels, size, layout and colour space survive", arguments: [
        (CGColorSpace.sRGB as String, 8, CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
        (CGColorSpace.displayP3 as String, 8, CGImageAlphaInfo.premultipliedLast.rawValue),
        (CGColorSpace.genericGrayGamma2_2 as String, 8, CGImageAlphaInfo.none.rawValue),
        (CGColorSpace.sRGB as String, 16, CGImageAlphaInfo.premultipliedLast.rawValue),
        (CGColorSpace.extendedSRGB as String, 16,
         CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue | CGBitmapInfo.floatComponents.rawValue),
    ] as [(String, Int, UInt32)])
    func roundTrip(space: String, bitsPerComponent: Int, info: UInt32) throws {
        let colorSpace = try #require(CGColorSpace(name: space as CFString))
        for (width, height) in [(1, 1), (37, 19), (448, 380)] {
            let image = try Self.picture(width: width, height: height, space: colorSpace, bitsPerComponent: bitsPerComponent, info: info, seed: UInt64(width))
            let encoded = try #require(LosslessPicture.encode(image, sourceSize: CGSize(width: 3840, height: 2160)))
            let decoded = try #require(LosslessPicture.decode(encoded))
            #expect(decoded.sourceSize == CGSize(width: 3840, height: 2160))
            #expect(decoded.image.width == image.width && decoded.image.height == image.height)
            #expect(decoded.image.bitsPerComponent == image.bitsPerComponent && decoded.image.bitsPerPixel == image.bitsPerPixel)
            #expect(decoded.image.bytesPerRow == image.bytesPerRow && decoded.image.bitmapInfo == image.bitmapInfo)
            #expect(decoded.image.colorSpace?.name == image.colorSpace?.name)
            #expect(try Self.pixels(decoded.image) == Self.pixels(image).prefix(image.bytesPerRow * image.height))
        }
    }

    @Test("A colour space without a name is kept by its profile")
    func profileOnlySpace() throws {
        let profile = try #require(CGColorSpace(name: CGColorSpace.adobeRGB1998)?.copyICCData())
        let space = try #require(CGColorSpace(iccData: profile))
        let image = try Self.picture(width: 20, height: 10, space: space, bitsPerComponent: 8, info: CGImageAlphaInfo.premultipliedLast.rawValue, seed: 3)
        let encoded = try #require(LosslessPicture.encode(image, sourceSize: .zero))
        let decoded = try #require(LosslessPicture.decode(encoded))
        #expect(decoded.image.colorSpace?.copyICCData() as Data? == profile as Data)
        #expect(try Self.pixels(decoded.image) == Self.pixels(image).prefix(image.bytesPerRow * image.height))
    }

    @Test("Damaged files are refused")
    func damaged() throws {
        let image = try Self.picture(width: 16, height: 16, space: try #require(CGColorSpace(name: CGColorSpace.sRGB)), bitsPerComponent: 8, info: CGImageAlphaInfo.premultipliedLast.rawValue, seed: 9)
        let encoded = try #require(LosslessPicture.encode(image, sourceSize: .zero))
        #expect(LosslessPicture.decode(Data()) == nil)
        #expect(LosslessPicture.decode(encoded.prefix(47)) == nil)
        #expect(LosslessPicture.decode(encoded.dropLast(5)) == nil)
        var wrongMagic = encoded
        wrongMagic[0] ^= 0xFF
        #expect(LosslessPicture.decode(wrongMagic) == nil)
    }

    /// A file with these words in place of the header's own, the rest unchanged.
    private static func replacing(_ words: [Int: UInt32], in encoded: Data) -> Data {
        var file = encoded
        for (index, word) in words {
            withUnsafeBytes(of: word.littleEndian) { file.replaceSubrange(index * 4..<index * 4 + 4, with: $0) }
        }
        return file
    }

    @Test("A header that claims more than a thumbnail holds is refused before anything is unpacked")
    func hostileHeader() throws {
        let image = try Self.picture(width: 16, height: 16, space: try #require(CGColorSpace(name: CGColorSpace.sRGB)), bitsPerComponent: 8, info: CGImageAlphaInfo.premultipliedLast.rawValue, seed: 5)
        let encoded = try #require(LosslessPicture.encode(image, sourceSize: .zero))
        // Rows and height whose product does not fit in an Int.
        #expect(LosslessPicture.decode(Self.replacing([2: .max, 5: .max], in: encoded)) == nil)
        // A picture of several gigabytes.
        #expect(LosslessPicture.decode(Self.replacing([1: 40_000, 2: 40_000, 5: 160_000], in: encoded)) == nil)
        // A colour space longer than the file.
        #expect(LosslessPicture.decode(Self.replacing([7: .max], in: encoded)) == nil)
        #expect(LosslessPicture.decode(Self.replacing([1: 0], in: encoded)) == nil)
    }

    @Test("Pixels that unpack to more or less than the header says are refused")
    func wrongLength() throws {
        let image = try Self.picture(width: 16, height: 16, space: try #require(CGColorSpace(name: CGColorSpace.sRGB)), bitsPerComponent: 8, info: CGImageAlphaInfo.premultipliedLast.rawValue, seed: 6)
        let encoded = try #require(LosslessPicture.encode(image, sourceSize: .zero))
        // The same pixels, said to be one row fewer or one row more.
        #expect(LosslessPicture.decode(Self.replacing([2: 15], in: encoded)) == nil)
        #expect(LosslessPicture.decode(Self.replacing([2: 17], in: encoded)) == nil)
        // A small file that unpacks to a megabyte, said to be a small picture.
        let header = encoded.prefix(48 + Int(UInt32(littleEndian: encoded.withUnsafeBytes { $0.load(fromByteOffset: 28, as: UInt32.self) })))
        let flood = try (Data(count: 1 << 20) as NSData).compressed(using: .lzfse) as Data
        #expect(LosslessPicture.decode(header + flood) == nil)
    }
}
