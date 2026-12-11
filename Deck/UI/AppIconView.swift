// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import ImageIO
import SwiftUI

struct AppIconView: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let appIconImage = Self.loadImage() {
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

    private static var cachedIcon: NSImage?

    static func loadImage() -> NSImage? {
        if let cachedIcon { return cachedIcon }

        if let resourcePath = Bundle.main.resourcePath {
            let iconPath = (resourcePath as NSString).appendingPathComponent("AppIconPNG/AppIcon.png")
            if FileManager.default.fileExists(atPath: iconPath),
               let image = downsampledIcon(atPath: iconPath, maxPixelSize: 256) {
                image.isTemplate = false
                cachedIcon = image
                return image
            }
        }

        if let iconName = Bundle.main.infoDictionary?["CFBundleIconFile"] as? String,
           let iconPath = Bundle.main.path(forResource: iconName, ofType: "icns"),
           let image = downsampledIcon(atPath: iconPath, maxPixelSize: 256) {
            image.isTemplate = false
            cachedIcon = image
            return image
        }

        guard let appIcon = NSApp.applicationIconImage else { return nil }
        appIcon.isTemplate = false
        cachedIcon = appIcon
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
