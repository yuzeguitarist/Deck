// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ClipItemCardCache {
    nonisolated final class SavedPreviewKey: NSObject {
        let uniqueId: String
        let storageGeneration: UInt64
        let maxPixelSize: Int
        let bytes: Data

        init(uniqueId: String, storageGeneration: UInt64, maxPixelSize: Int, bytes: Data) {
            self.uniqueId = uniqueId
            self.storageGeneration = storageGeneration
            self.maxPixelSize = maxPixelSize
            self.bytes = bytes
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(uniqueId)
            hasher.combine(storageGeneration)
            hasher.combine(maxPixelSize)
            hasher.combine(bytes.count)
            return hasher.finalize()
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? SavedPreviewKey else { return false }
            return uniqueId == other.uniqueId && storageGeneration == other.storageGeneration &&
                maxPixelSize == other.maxPixelSize && bytes == other.bytes
        }
    }

    static func canReusePlaintextPreview(storageGeneration: UInt64) -> Bool {
        let manager = DeckSQLManager.shared
        return manager.currentStorageGeneration == storageGeneration &&
            !manager.encryptionMigrationInProgress && !DeckUserDefaults.securityModeEnabled
    }

    static let thumbnailCache: NSCache<NSObject, CGImage> = {
        let cache = NSCache<NSObject, CGImage>()
        cache.countLimit = 128
        // Rough memory cap (bytes) for thumbnails to avoid unbounded growth.
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    static let imageFileSizeCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 1024
        return cache
    }()
}

extension ClipItemCardView {
    static func clearPanelVisualCaches() {
        ClipItemCardCache.thumbnailCache.removeAllObjects()
    }
}
