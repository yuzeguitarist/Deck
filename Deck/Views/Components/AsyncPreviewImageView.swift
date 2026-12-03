// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Async Preview Image

struct AsyncPreviewImageView: View {
    let item: ClipboardItem

    @State private var cgImage: CGImage?
    @State private var isLoading = false

    private var maxPixelSize: Int {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        // Preview is up to ~600pt wide; decode at ~2x for retina.
        return max(256, Int(600 * scale))
    }

    var body: some View {
        Group {
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 600, maxHeight: 400)
            } else {
                RoundedRectangle(cornerRadius: Const.radius)
                    .fill(.gray.opacity(0.15))
                    .overlay {
                        if isLoading {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "photo")
                                .font(.system(size: 24))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(maxWidth: 600, maxHeight: 400)
            }
        }
        .task(id: item.uniqueId) {
            await loadIfNeeded()
        }
    }

    @MainActor
    private func loadIfNeeded() async {
        guard cgImage == nil else { return }

        let cacheKey = ("preview:" + item.uniqueId) as NSString
        if let cached = ClipItemCardCache.thumbnailCache.object(forKey: cacheKey) {
            cgImage = cached
            return
        }

        let data = (item.previewData?.isEmpty == false ? item.previewData : nil) ?? item.resolvedData() ?? item.data
        guard !data.isEmpty else { return }

        isLoading = true
        let maxPixel = maxPixelSize
        let decoded = await Task.detached(priority: .userInitiated) {
            ClipItemCardView.downsampledCGImage(from: data, maxPixelSize: maxPixel)
        }.value
        isLoading = false

        if let decoded {
            ClipItemCardCache.thumbnailCache.setObject(decoded, forKey: cacheKey, cost: decoded.bytesPerRow * decoded.height)
        }
        cgImage = decoded
    }
}
