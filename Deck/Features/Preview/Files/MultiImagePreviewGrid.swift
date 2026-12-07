// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

private struct MultiImagePreviewGrid: View {
    let paths: [String]

    private let columns = [
        GridItem(.adaptive(minimum: 110), spacing: 10, alignment: .top)
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(paths, id: \.self) { path in
                ImageThumbnailCell(path: path)
            }
        }
    }
}

private struct ImageThumbnailCell: View {
    let path: String

    @State private var cgImage: CGImage?
    @State private var isLoading = false

    private var maxPixelSize: Int {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        return Int(140 * scale)
    }

    var body: some View {
        ZStack {
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Image(nsImage: IconCache.shared.icon(forFile: resolvedPath()))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(.secondary)
                    .padding(18)
            }
        }
        .frame(width: 120, height: 120)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: path) {
            await loadThumbnail()
        }
    }

    @MainActor
    private func loadThumbnail() async {
        guard cgImage == nil else { return }
        let url = resolvedURL()
        let maxPixel = maxPixelSize
        isLoading = true
        let decoded = await Task.detached(priority: .userInitiated) {
            Self.downsampledCGImage(from: url, maxPixelSize: maxPixel)
        }.value
        isLoading = false
        cgImage = decoded
    }

    private func resolvedPath() -> String {
        if path.hasPrefix("file://"), let url = URL(string: path) {
            return url.path
        }
        return path
    }

    private func resolvedURL() -> URL {
        if path.hasPrefix("file://"), let url = URL(string: path) {
            return url
        }
        return URL(fileURLWithPath: path)
    }

    nonisolated private static func downsampledCGImage(from url: URL, maxPixelSize: Int) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary

        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
    }
}
