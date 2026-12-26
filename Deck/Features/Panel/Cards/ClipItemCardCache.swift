// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum ClipItemCardCache {
    nonisolated final class SavedPreviewKey: NSObject {
        let uniqueId: String
        let storageGeneration: UInt64
        let maxPixelSize: Int

        init(uniqueId: String, storageGeneration: UInt64, maxPixelSize: Int) {
            self.uniqueId = uniqueId
            self.storageGeneration = storageGeneration
            self.maxPixelSize = maxPixelSize
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(uniqueId)
            hasher.combine(storageGeneration)
            hasher.combine(maxPixelSize)
            return hasher.finalize()
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? SavedPreviewKey else { return false }
            return uniqueId == other.uniqueId && storageGeneration == other.storageGeneration &&
                maxPixelSize == other.maxPixelSize
        }
    }

    static func canReusePlaintextPreview(storageGeneration: UInt64) -> Bool {
        let manager = DeckSQLManager.shared
        return manager.currentStorageGeneration == storageGeneration &&
            !manager.encryptionMigrationInProgress && !DeckUserDefaults.securityModeEnabled
    }

    /// The pixels of a picture, without the picture. Core Animation keeps a copy of every picture it has
    /// shown for as long as the picture lives, so a cache of pictures would hold each one twice; a picture
    /// made from these pixels for a card lives only as long as the card. Falls back to retaining the original
    /// `CGImage` when it cannot be reconstructed without a color space or decode array.
    final class Pixels {
        private enum Backing {
            case raw(
                provider: CGDataProvider,
                width: Int,
                height: Int,
                bitsPerComponent: Int,
                bitsPerPixel: Int,
                bytesPerRow: Int,
                space: CGColorSpace,
                bitmapInfo: CGBitmapInfo,
                shouldInterpolate: Bool,
                renderingIntent: CGColorRenderingIntent
            )
            case image(CGImage)
        }

        private let backing: Backing
        let cost: Int

        init(_ image: CGImage) {
            cost = image.bytesPerRow * image.height
            if let provider = image.dataProvider, let space = image.colorSpace, image.decode == nil {
                backing = .raw(
                    provider: provider,
                    width: image.width,
                    height: image.height,
                    bitsPerComponent: image.bitsPerComponent,
                    bitsPerPixel: image.bitsPerPixel,
                    bytesPerRow: image.bytesPerRow,
                    space: space,
                    bitmapInfo: image.bitmapInfo,
                    shouldInterpolate: image.shouldInterpolate,
                    renderingIntent: image.renderingIntent
                )
            } else {
                backing = .image(image)
            }
        }

        func makeImage() -> CGImage? {
            switch backing {
            case .raw(let provider, let width, let height, let bitsPerComponent, let bitsPerPixel,
                      let bytesPerRow, let space, let bitmapInfo, let shouldInterpolate, let renderingIntent):
                CGImage(
                    width: width, height: height, bitsPerComponent: bitsPerComponent, bitsPerPixel: bitsPerPixel,
                    bytesPerRow: bytesPerRow, space: space, bitmapInfo: bitmapInfo, provider: provider, decode: nil,
                    shouldInterpolate: shouldInterpolate, intent: renderingIntent
                )
            case .image(let image):
                image
            }
        }
    }

    private static let thumbnailCache: NSCache<NSObject, Pixels> = {
        let cache = NSCache<NSObject, Pixels>()
        cache.countLimit = 24
        // Keep the fallback CGImage cache tiny; scrolling cards use fixed-slot CardSurfacePool.
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    static func thumbnail(forKey key: NSObject) -> CGImage? {
        thumbnailCache.object(forKey: key)?.makeImage()
    }

    /// Keeps the pixels of `image`; `extraCost` counts what the key holds besides.
    static func setThumbnail(_ image: CGImage, forKey key: NSObject, extraCost: Int = 0) {
        let pixels = Pixels(image)
        thumbnailCache.setObject(pixels, forKey: key, cost: pixels.cost + extraCost)
    }

    static func removeAllThumbnails() {
        thumbnailCache.removeAllObjects()
    }

    static let imageFileSizeCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 1024
        return cache
    }()
}

extension ClipItemCardView {
    static func clearPanelVisualCaches() {
        ClipItemCardCache.removeAllThumbnails()
        ClipItemCardCache.imageFileSizeCache.removeAllObjects()
        CardSurfacePool.shared.drainAndReleaseAll()
        CardTextSurfacePool.shared.drainAndReleaseAll()
        CheckerboardBackground.clearCache()
        VerticalHistoryRowView.clearSymbolCache()
        HorizontalHistoryCardView.clearCaches()
        IconCache.clearIfInitialized()
        LinkPreviewDetailView.clearCaches()
        MarkdownCardPreview.clearRenderedCache()
        MarkdownPreviewCache.removeAll()
    }
}
