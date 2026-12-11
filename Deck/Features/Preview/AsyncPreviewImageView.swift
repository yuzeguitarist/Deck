// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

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
        .onDisappear {
            cgImage = nil
            isLoading = false
        }
    }

    @MainActor
    private func loadIfNeeded() async {
        guard cgImage == nil else { return }

        let cacheKey = ("preview:" + item.uniqueId) as NSString
        if let cached = ClipItemCardCache.thumbnail(forKey: cacheKey) {
            cgImage = cached
            return
        }

        isLoading = true
        let maxPixel = maxPixelSize
        let currentItem = item
        let previewData: Data?
        if let existing = currentItem.previewData, !existing.isEmpty {
            previewData = existing
        } else if currentItem.hasStoredPreviewData {
            previewData = await currentItem.loadPreviewData()
        } else {
            previewData = nil
        }
        let blobPath = currentItem.blobPath
        let inlineData = currentItem.hasFullData && !currentItem.data.isEmpty ? currentItem.data : nil
        let decoded = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let data = previewData ?? inlineData ?? blobPath.flatMap { BlobStorage.loadForBackgroundThumbnail(path: $0) }
            guard let data, !data.isEmpty else { return nil }
            return ClipItemCardView.downsampledCGImage(from: data, maxPixelSize: maxPixel)
        }.value
        isLoading = false

        guard !Task.isCancelled else { return }
        if let decoded {
            ClipItemCardCache.setThumbnail(decoded, forKey: cacheKey)
        }
        cgImage = decoded
    }
}
