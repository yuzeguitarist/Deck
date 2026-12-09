// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture small enough for the record of a clip, with the size of the original.
nonisolated struct ClipThumbnail: Sendable {
    static let longestSide = 480
    static let largestSize = 32 * 1024

    let data: Data
    let width: Int
    let height: Int

    init?(of image: Original) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let source = switch image {
        case .data(let data): CGImageSourceCreateWithData(data as CFData, options)
        case .file(let url): CGImageSourceCreateWithURL(url as CFURL, options)
        }
        guard let source, let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              let data = Self.thumbnail(of: source) else { return nil }
        self.data = data
        // From 5 on, the picture is stored on its side.
        let isTurned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        self.width = isTurned ? height : width
        self.height = isTurned ? width : height
    }

    private static func thumbnail(of source: CGImageSource) -> Data? {
        for side in [longestSide, 320, 200, 96] {
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCache: false
            ] as CFDictionary
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
            for quality in [0.7, 0.5, 0.3] {
                // Some virtual Macs cannot write HEIC.
                guard let data = encode(image, as: .heic, quality: quality) ?? encode(image, as: .jpeg, quality: quality) else { return nil }
                if data.count <= largestSize { return data }
            }
        }
        return nil
    }

    private static func encode(_ image: CGImage, as type: UTType, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
