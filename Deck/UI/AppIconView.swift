// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import ImageIO
import SwiftUI

struct AppIconView: View {
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let isDark = colorScheme == .dark
        Group {
            if let appIconImage = Self.loadImage(isDark: isDark, pointSize: size, displayScale: displayScale) {
                Image(nsImage: appIconImage)
                    .resizable()
                    .renderingMode(.original)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.22)
                        .fill(LinearGradient(
                            colors: [Color(hex: "1976D2"), Color(hex: "42A5F5")],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: size, height: size)

                    Image(systemName: "clipboard.fill")
                        .font(.system(size: size * 0.45, weight: .medium))
                        .foregroundStyle(.white)
                }
            }
        }
    }

    @MainActor
    private static var iconCache = AppIconAppearanceResolver.Cache<NSImage>(maxEntries: 8)

    @MainActor
    static func loadImage(
        isDark: Bool? = nil,
        pointSize: CGFloat = 128,
        displayScale: CGFloat = 2
    ) -> NSImage? {
        let resolvedDark = isDark ?? (NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        let variant = AppIconAppearanceResolver.variant(isDark: resolvedDark)
        let maxPixelSize = AppIconAppearanceResolver.targetMaxPixelSize(
            pointSize: Double(pointSize),
            displayScale: Double(displayScale)
        )
        let key = AppIconAppearanceResolver.CacheKey(variant: variant, maxPixelSize: maxPixelSize)
        if let cached = iconCache.image(for: key) {
            return cached
        }

        for resourceName in AppIconAppearanceResolver.candidateBundleResources(for: variant) {
            if let iconPath = Bundle.main.path(forResource: resourceName, ofType: "png"),
               let image = downsampledIcon(atPath: iconPath, maxPixelSize: maxPixelSize) {
                image.isTemplate = false
                iconCache.store(image, for: key)
                return image
            }
        }

        if let resourcePath = Bundle.main.resourcePath {
            let iconPath = (resourcePath as NSString).appendingPathComponent("AppIconPNG/AppIcon.png")
            if FileManager.default.fileExists(atPath: iconPath),
               let image = downsampledIcon(atPath: iconPath, maxPixelSize: maxPixelSize) {
                image.isTemplate = false
                iconCache.store(image, for: key)
                return image
            }
        }

        if let iconName = Bundle.main.infoDictionary?["CFBundleIconFile"] as? String,
           let iconPath = Bundle.main.path(forResource: iconName, ofType: "icns"),
           let image = downsampledIcon(atPath: iconPath, maxPixelSize: maxPixelSize) {
            image.isTemplate = false
            iconCache.store(image, for: key)
            return image
        }

        guard let appIcon = NSApp.applicationIconImage else { return nil }
        appIcon.isTemplate = false
        iconCache.store(appIcon, for: key)
        return appIcon
    }

    private static func downsampledIcon(atPath path: String, maxPixelSize: Int) -> NSImage? {
        let url = URL(fileURLWithPath: path)
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceShouldCache: false,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width / 2, height: cgImage.height / 2))
            }
        }
        return NSImage(contentsOfFile: path)
    }
}
