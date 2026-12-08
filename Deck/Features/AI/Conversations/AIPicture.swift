// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture that goes with a message, in a form and size every service takes. The chat's file says
/// what it is; the picture itself lies beside it (see `AIConversationStore`).
nonisolated struct AIPicture: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    /// "image/png", "image/jpeg", "image/gif" or "image/webp".
    let type: String
    let width: Int
    let height: Int
    /// What is sent. Nil for a picture that was saved, until a model is to see it.
    var data: Data?

    private enum CodingKeys: String, CodingKey {
        case id, type, width, height
    }

    static func == (one: AIPicture, other: AIPicture) -> Bool {
        one.id == other.id
    }

    /// More than this along its longer edge costs tokens and shows a model nothing new.
    private static let longestEdge = 2_000
    /// Services refuse pictures of more than 5 MB, counted after they were encoded as text.
    private static let largestSize = 3_500_000
    private static let types: [UTType] = [.png, .jpeg, .gif, .webP]

    /// The picture in `data`, or nil when there is none.
    init?(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        id = UUID()
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let isUpright = (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1
        if let type, let mime = type.preferredMIMEType, Self.types.contains(type), isUpright,
           max(width, height) <= Self.longestEdge, data.count <= Self.largestSize, let clean = Self.withoutMetadata(source, type, data) {
            self.type = mime
            (self.width, self.height) = (width, height)
            self.data = clean
            return
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(Self.longestEdge, max(width, height))
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary), let encoded = Self.jpeg(image) else { return nil }
        self.type = "image/jpeg"
        (self.width, self.height) = (image.width, image.height)
        self.data = encoded
    }

    /// The same picture without where, when and with what it was taken; nil when it has to be encoded again for that.
    private static func withoutMetadata(_ source: CGImageSource, _ type: UTType, _ data: Data) -> Data? {
        let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil)
        guard let tags = metadata.flatMap(CGImageMetadataCopyTags) as? [CGImageMetadataTag], !tags.isEmpty else { return data }
        let clean = NSMutableData()
        guard [.png, .jpeg].contains(type), CGImageSourceGetCount(source) == 1,
              let destination = CGImageDestinationCreateWithData(clean, type.identifier as CFString, 1, nil) else { return nil }
        if type == .png {
            // Image I/O leaves the metadata in a PNG that it copies, and encoding one again loses nothing.
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            return CGImageDestinationFinalize(destination) && clean.length <= largestSize ? clean as Data : nil
        }
        let options: [CFString: Any] = [kCGImageDestinationMetadata: CGImageMetadataCreateMutable(), kCGImageDestinationMergeMetadata: false]
        return CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil) ? clean as Data : nil
    }

    /// Transparent parts become white.
    private static func jpeg(_ image: CGImage) -> Data? {
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(frame)
        context.draw(image, in: frame)
        let data = NSMutableData()
        guard let flat = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, flat, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// The name of its file.
    var fileName: String {
        id.uuidString + "." + (UTType(mimeType: type)?.preferredFilenameExtension ?? "jpeg")
    }

    /// About what a model counts for it.
    var tokens: Int {
        min(4_800, width * height / 750 + 1)
    }

    /// As an address that holds the picture itself.
    var dataURL: String {
        "data:\(type);base64,\(base64)"
    }

    var base64: String {
        data?.base64EncodedString() ?? ""
    }
}
