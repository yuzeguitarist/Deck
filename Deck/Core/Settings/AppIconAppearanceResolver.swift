// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Pure appearance-aware app icon resolution and caching policy.
/// Keeps Light and Dark renditions strictly segregated so Dark Mode never displays a cached Light icon.
enum AppIconAppearanceResolver {
    enum Variant: String, Hashable, Sendable {
        case light
        case dark
    }

    struct CacheKey: Hashable, Sendable {
        let variant: Variant
        let maxPixelSize: Int
    }

    struct Cache<Image> {
        let maxEntries: Int
        private var entries: [CacheKey: Image] = [:]
        private var insertionOrder: [CacheKey] = []

        init(maxEntries: Int = 8) {
            self.maxEntries = max(2, maxEntries)
        }

        var count: Int { entries.count }

        func image(for key: CacheKey) -> Image? {
            entries[key]
        }

        mutating func store(_ image: Image, for key: CacheKey) {
            if entries[key] != nil {
                entries[key] = image
                return
            }
            while entries.count >= maxEntries, let evicted = insertionOrder.first {
                insertionOrder.removeFirst()
                entries.removeValue(forKey: evicted)
            }
            entries[key] = image
            insertionOrder.append(key)
        }

        mutating func clear() {
            entries.removeAll()
            insertionOrder.removeAll()
        }
    }

    static func variant(isDark: Bool) -> Variant {
        isDark ? .dark : .light
    }

    /// Bundle resource stems (`.png`) in priority order for the requested appearance.
    /// Rendered from `Deck/Resources/deck.icon` via Xcode `ictool` during build.
    static func candidateBundleResources(for variant: Variant) -> [String] {
        switch variant {
        case .dark:
            return ["AppIconDark@2x", "AppIconDark"]
        case .light:
            return ["AppIconLight@2x", "AppIconLight"]
        }
    }

    /// Quantizes requested display size into bounded pixel buckets so cache cardinality stays tiny.
    static func targetMaxPixelSize(
        pointSize: Double,
        displayScale: Double,
        minimumPixels: Int = 128,
        maximumPixels: Int = 512
    ) -> Int {
        let lower = max(64, minimumPixels)
        let upper = max(lower, maximumPixels)
        let scale = max(1.0, displayScale)
        let rawPixels = Int(ceil(max(0.0, pointSize) * scale))
        let clamped = min(upper, max(lower, rawPixels))
        let bucket = 64
        let rounded = ((clamped + bucket - 1) / bucket) * bucket
        return min(upper, rounded)
    }

    /// Verifies that the dark icon rendition is genuinely darker than the light rendition.
    static func isDarkRenditionVisuallyDistinct(
        lightLuminance: Double,
        darkLuminance: Double,
        minimumDelta: Double = 0.25
    ) -> Bool {
        let requiredDelta = max(0.0625, minimumDelta)
        return (lightLuminance - darkLuminance) >= requiredDelta
    }
}
