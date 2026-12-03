// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ClipItemCardCache {
    static let thumbnailCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 128
        // Rough memory cap (bytes) for thumbnails to avoid unbounded growth.
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    static let iconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 512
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
        ClipItemCardCache.iconCache.removeAllObjects()
    }
}
