// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("AppIconAppearanceResolver Unit & Property Tests")
struct AppIconAppearanceTests {
    private struct SeededRNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
        mutating func int(in range: ClosedRange<Int>) -> Int {
            let span = UInt64(range.upperBound - range.lowerBound + 1)
            return range.lowerBound + Int(next() % span)
        }
        mutating func bool() -> Bool { (next() & 1) == 1 }
    }

    // MARK: - Split Unit Tests: Variant Resolution & Resource Priority

    @Test func variantMappingAndCandidateResourcesNeverCrossAppearances() {
        #expect(AppIconAppearanceResolver.variant(isDark: false) == .light)
        #expect(AppIconAppearanceResolver.variant(isDark: true) == .dark)

        let darkCandidates = AppIconAppearanceResolver.candidateBundleResources(for: .dark)
        let lightCandidates = AppIconAppearanceResolver.candidateBundleResources(for: .light)

        #expect(darkCandidates == ["AppIconDark@2x", "AppIconDark"])
        #expect(lightCandidates == ["AppIconLight@2x", "AppIconLight"])
        #expect(darkCandidates.allSatisfy { !$0.contains("Light") })
        #expect(lightCandidates.allSatisfy { !$0.contains("Dark") })
    }

    // MARK: - Split Unit Tests: Appearance-Keyed Cache (Anti-Regression for Light Icon Stuck in Dark Mode)

    /// Reproduces the exact About-page bug where caching a single light `NSImage` caused Dark Mode
    /// to render the cached light icon instead of loading the dark rendition.
    @Test func cacheStrictlySegregatesLightAndDarkRenditions() {
        var cache = AppIconAppearanceResolver.Cache<String>(maxEntries: 4)
        let lightKey = AppIconAppearanceResolver.CacheKey(variant: .light, maxPixelSize: 256)
        let darkKey = AppIconAppearanceResolver.CacheKey(variant: .dark, maxPixelSize: 256)

        cache.store("light-pixels", for: lightKey)
        #expect(cache.image(for: lightKey) == "light-pixels")
        #expect(cache.image(for: darkKey) == nil)

        cache.store("dark-pixels", for: darkKey)
        #expect(cache.image(for: lightKey) == "light-pixels")
        #expect(cache.image(for: darkKey) == "dark-pixels")
        #expect(cache.count == 2)

        // Updating an existing key replaces in-place without inflating count.
        cache.store("dark-pixels-v2", for: darkKey)
        #expect(cache.image(for: darkKey) == "dark-pixels-v2")
        #expect(cache.count == 2)

        cache.clear()
        #expect(cache.count == 0)
        #expect(cache.image(for: lightKey) == nil)
        #expect(cache.image(for: darkKey) == nil)
    }

    @Test func cacheEnforcesMaxEntriesAndMinimumCapacityOfTwo() {
        // Capacity below 2 clamps to 2 so at least one Light and one Dark rendition fit simultaneously.
        var tiny = AppIconAppearanceResolver.Cache<Int>(maxEntries: 1)
        #expect(tiny.maxEntries == 2)

        let k1 = AppIconAppearanceResolver.CacheKey(variant: .light, maxPixelSize: 128)
        let k2 = AppIconAppearanceResolver.CacheKey(variant: .dark, maxPixelSize: 128)
        let k3 = AppIconAppearanceResolver.CacheKey(variant: .dark, maxPixelSize: 256)

        tiny.store(1, for: k1)
        tiny.store(2, for: k2)
        #expect(tiny.count == 2)
        tiny.store(3, for: k3)
        #expect(tiny.count == 2)
        #expect(tiny.image(for: k1) == nil)
        #expect(tiny.image(for: k2) == 2)
        #expect(tiny.image(for: k3) == 3)
    }

    // MARK: - Split Unit Tests: Pixel Bucketing & Dark Luminance Contrast Check

    @Test func targetMaxPixelSizeQuantizesAndClampsBoundaries() {
        // Settings About header icon (72pt @ 2x = 144px -> quantized to 192px bucket).
        #expect(AppIconAppearanceResolver.targetMaxPixelSize(pointSize: 72, displayScale: 2) == 192)
        // Exact multiple of 64 stays exact (128pt @ 2x = 256px).
        #expect(AppIconAppearanceResolver.targetMaxPixelSize(pointSize: 128, displayScale: 2) == 256)
        // Small icon clamps to minimumPixels (128).
        #expect(AppIconAppearanceResolver.targetMaxPixelSize(pointSize: 16, displayScale: 1) == 128)
        // Huge icon clamps to maximumPixels (512).
        #expect(AppIconAppearanceResolver.targetMaxPixelSize(pointSize: 600, displayScale: 2) == 512)
        // Invalid scale/pointSize/minimumPixels/maximumPixels clamp safely.
        #expect(AppIconAppearanceResolver.targetMaxPixelSize(pointSize: -20, displayScale: 0, minimumPixels: 16, maximumPixels: 512) == 64)
        #expect(AppIconAppearanceResolver.targetMaxPixelSize(pointSize: 100, displayScale: 2, minimumPixels: 192, maximumPixels: 128) == 192)
        // Non-integer product uses ceiling before bucketing (64.1pt @ 1x -> 65px -> 128px bucket).
        #expect(AppIconAppearanceResolver.targetMaxPixelSize(pointSize: 64.1, displayScale: 1, minimumPixels: 64, maximumPixels: 512) == 128)
        // Exact 64pt @ 1x stays at 64px bucket.
        #expect(AppIconAppearanceResolver.targetMaxPixelSize(pointSize: 64.0, displayScale: 1, minimumPixels: 64, maximumPixels: 512) == 64)
    }

    @Test func darkRenditionLuminanceCheckRejectsLightFallbackAndAcceptsDarkIcon() {
        // Measured deck.icon exports: Default avgLum = 0.8855, Dark avgLum = 0.3701.
        #expect(AppIconAppearanceResolver.isDarkRenditionVisuallyDistinct(lightLuminance: 0.8855, darkLuminance: 0.3701) == true)
        // Pre-fix bug: both appearances rendered the exact same light .icns (0.8855 vs 0.8855).
        #expect(AppIconAppearanceResolver.isDarkRenditionVisuallyDistinct(lightLuminance: 0.8855, darkLuminance: 0.8855) == false)
        // Exact binary-representable boundary delta (0.25) passes; below boundary (0.1875) fails.
        #expect(AppIconAppearanceResolver.isDarkRenditionVisuallyDistinct(lightLuminance: 0.75, darkLuminance: 0.50, minimumDelta: 0.25) == true)
        #expect(AppIconAppearanceResolver.isDarkRenditionVisuallyDistinct(lightLuminance: 0.75, darkLuminance: 0.5625, minimumDelta: 0.25) == false)
        // Zero/negative minimumDelta still enforces a positive 0.0625 floor so identical icons can never pass.
        #expect(AppIconAppearanceResolver.isDarkRenditionVisuallyDistinct(lightLuminance: 0.50, darkLuminance: 0.50, minimumDelta: 0.0) == false)
        #expect(AppIconAppearanceResolver.isDarkRenditionVisuallyDistinct(lightLuminance: 0.5625, darkLuminance: 0.50, minimumDelta: 0.0) == true)
        #expect(AppIconAppearanceResolver.isDarkRenditionVisuallyDistinct(lightLuminance: 0.53125, darkLuminance: 0.50, minimumDelta: 0.0) == false)
    }

    // MARK: - Property-Based Tests (2,000 Randomized Trials)

    @Test func propertyAppearanceCacheNeverAliasesLightAndDarkUnderRandomTraffic() {
        var rng = SeededRNG(state: 0xDA4C_1C04_7777_0001)
        var cache = AppIconAppearanceResolver.Cache<AppIconAppearanceResolver.CacheKey>(maxEntries: 6)

        for _ in 0..<2_000 {
            let isDark = rng.bool()
            let pointSize = Double(rng.int(in: 12...400))
            let scale = Double(rng.int(in: 1...3))
            let px = AppIconAppearanceResolver.targetMaxPixelSize(pointSize: pointSize, displayScale: scale)
            #expect(px >= 128 && px <= 512)

            let key = AppIconAppearanceResolver.CacheKey(
                variant: AppIconAppearanceResolver.variant(isDark: isDark),
                maxPixelSize: px
            )
            if rng.int(in: 0...20) == 0 {
                cache.clear()
                #expect(cache.count == 0)
            } else {
                cache.store(key, for: key)
                let hit = cache.image(for: key)
                #expect(hit == key)
                #expect(hit?.variant == (isDark ? .dark : .light))

                let oppositeKey = AppIconAppearanceResolver.CacheKey(
                    variant: isDark ? .light : .dark,
                    maxPixelSize: px
                )
                if let oppositeHit = cache.image(for: oppositeKey) {
                    #expect(oppositeHit.variant != key.variant)
                }
            }
            #expect(cache.count <= cache.maxEntries)
        }
    }
}
