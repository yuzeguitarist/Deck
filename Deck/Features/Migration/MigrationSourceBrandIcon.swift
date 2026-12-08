// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Brand image of a migration source from the bundle (PNG under `Resources/MigrationSourceIcons`, without extension).
enum MigrationSourceBrandImage {
    private static let assetNameById: [String: String] = [
        "maccy": "maccy-icon-192",
        "paste": "paste-icon-192",
        "pastenow": "pastenow-icon-192",
        "flycut": "flycut-icon-192",
        "pastebar": "pastebar-icon-192",
        "cliperx": "cliperx-icon-192"
    ]

    static func assetName(for sourceId: String) -> String? {
        assetNameById[sourceId]
    }

    /// Relative edge length of the brand image inside its rounded-square container in lists (1 = fills edge to edge). The PasteNow source image is still slightly large after normalization, so it is scaled down a bit in code.
    static func brandFillScale(for sourceId: String) -> CGFloat {
        sourceId == "pastenow" ? 0.8 : 1.0
    }

    /// A black drawing on nothing, which dark mode would swallow. It gets a white tile.
    static func isDrawnWithoutTile(_ name: String) -> Bool {
        name == "pastebar-icon-192"
    }

    /// Loose PNGs at the resource root live in `Contents/Resources` and must be loaded via file URL; `Image(_:)` only reads the Asset Catalog and would wrongly report not found.
    static func nsImage(fromBundlePNG name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }
}

/// Migration list row icon: prefers the bundle brand PNG, otherwise an SF Symbol.
/// Corners use `RoundedRectangle(..., style: .continuous)`, matching the system icon curve.
/// Note: when `brandFillScale < 1`, do not center the image in a smaller `frame`; the corners would be transparent and the clip outline would land on the PNG's own small corner radius, looking like "square corners".
struct MigrationSourceBrandIcon: View {
    let systemName: String
    let bundleImageName: String?
    /// Applies only to the bundle brand image; SF Symbols still fill the container.
    var brandFillScale: CGFloat = 1.0
    var containerSize: CGFloat = 40
    var systemForeground: Color = .primary

    /// Matches the corner ratio commonly used for macOS / iOS app icon masks (about 22.37% of the short side).
    private var squircleRadius: CGFloat {
        containerSize * 0.2237
    }

    private var squircle: RoundedRectangle {
        RoundedRectangle(cornerRadius: squircleRadius, style: .continuous)
    }

    var body: some View {
        let fill = min(max(brandFillScale, 0.1), 1.0)
        ZStack {
            if let bundleImageName,
               let nsImage = MigrationSourceBrandImage.nsImage(fromBundlePNG: bundleImageName) {
                let hasTile = !MigrationSourceBrandImage.isDrawnWithoutTile(bundleImageName)
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .padding(hasTile ? 0 : containerSize * 0.17)
                    .background(hasTile ? Color.clear : Color.white)
                    // Draw on an oversized canvas and scale down so the corners still have pixels; the rounded corners come from the outer `continuous` clip, avoiding the illusion of "only a square image in the middle".
                    .frame(width: containerSize / fill, height: containerSize / fill)
                    .scaleEffect(fill)
            } else {
                Image(systemName: systemName)
                    .font(.system(size: containerSize * 0.42, weight: .semibold))
                    .foregroundStyle(systemForeground)
                    .frame(width: containerSize, height: containerSize)
                    .background(Color.primary.opacity(0.08))
            }
        }
        .frame(width: containerSize, height: containerSize)
        .compositingGroup()
        .clipShape(squircle, style: FillStyle(eoFill: false, antialiased: true))
    }
}
