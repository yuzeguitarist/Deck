// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct ImageFilePreviewView: View {
    let path: String

    @State private var cgImage: CGImage?
    @State private var isLoading = false
    private nonisolated static let maximumDecodePixelSize = 4096

    private var maxPixelSize: Int {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let headroom = 1.6
        return min(Int(520 * scale * headroom), Self.maximumDecodePixelSize)
    }

    var body: some View {
        ZStack {
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else if isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Image(nsImage: IconCache.shared.icon(forFile: path))
                    .resizable()
                    .frame(width: 64, height: 64)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: path) {
            await loadThumbnail()
        }
    }

    @MainActor
    private func loadThumbnail() async {
        guard cgImage == nil else { return }
        isLoading = true
        let url = URL(fileURLWithPath: path)
        let maxPixel = maxPixelSize
        let decoded = await Task.detached(priority: .userInitiated) {
            Self.downsampledCGImage(from: url, maxPixelSize: maxPixel)
        }.value
        isLoading = false
        cgImage = decoded
    }

    nonisolated private static func downsampledCGImage(from url: URL, maxPixelSize: Int) -> CGImage? {
        if url.isFileURL, !FileManager.default.fileExists(atPath: url.path) {
            return nil
        }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(maxPixelSize, maximumDecodePixelSize))
        ] as CFDictionary

        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
    }
}
