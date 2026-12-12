// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

struct ClipboardImagePreviewView: View {
    let item: ClipboardItem

    @Environment(\.displayScale) private var displayScale

    @State private var loadedImage: (itemID: String, image: CGImage, pixelBounds: CGSize?)?
    @State private var unavailableRequest: String?
    @State private var zoomScale: CGFloat = 1
    @GestureState private var gestureMagnification: CGFloat = 1

    private let minZoomScale: CGFloat = 1
    private let maxZoomScale: CGFloat = 6
    private let zoomStep: CGFloat = 0.25
    private static let maximumDecodePixelSize = 4096

    private var cgImage: CGImage? {
        guard let loadedImage, loadedImage.itemID == item.uniqueId else { return nil }
        return loadedImage.image
    }

    var body: some View {
        GeometryReader { geo in
            let decodeBounds = pixelBounds(for: geo.size)
            let taskKey = "\(item.uniqueId)|\(Int(decodeBounds.width))x\(Int(decodeBounds.height))"

            ZStack(alignment: .topTrailing) {
                TransparencyCheckerboardBackground()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                ScrollView([.horizontal, .vertical]) {
                    ZStack {
                        Color.clear
                            .frame(
                                width: max(geo.size.width, displayedImageSize(in: geo.size).width),
                                height: max(geo.size.height, displayedImageSize(in: geo.size).height)
                            )

                        if let cgImage {
                            Image(decorative: cgImage, scale: 1)
                                .resizable()
                                .interpolation(.high)
                                .antialiased(true)
                                .overlay { ImageTextSelection(itemID: item.uniqueId, image: cgImage) }
                                .frame(
                                    width: displayedImageSize(in: geo.size).width,
                                    height: displayedImageSize(in: geo.size).height
                                )
                        } else if unavailableRequest != taskKey {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "photo")
                                .font(.system(size: 28))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
                .contentShape(Rectangle())
                .simultaneousGesture(magnificationGesture)
                .onTapGesture(count: 2) {
                    toggleQuickZoom()
                }

                if cgImage != nil {
                    zoomControls
                        .padding(12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: taskKey, priority: .userInitiated) {
                await loadImage(request: taskKey, pixelBounds: decodeBounds)
            }
            .onChange(of: item.uniqueId) { _, _ in
                zoomScale = 1
            }
        }
    }

    private var quantizedZoomScale: CGFloat {
        (zoomScale * 2).rounded(.up) / 2
    }

    private var displayedZoomScale: CGFloat {
        clampedZoom(zoomScale * gestureMagnification)
    }

    private var zoomPercentageText: String {
        "\(Int((displayedZoomScale * 100).rounded()))%"
    }

    private func pixelBounds(for size: CGSize) -> CGSize {
        let scale = displayScale * quantizedZoomScale
        let limit = CGFloat(Self.maximumDecodePixelSize)
        return CGSize(
            width: min(max((size.width * scale).rounded(.up), 1), limit),
            height: min(max((size.height * scale).rounded(.up), 1), limit)
        )
    }

    private func clampedZoom(_ value: CGFloat) -> CGFloat {
        min(max(value, minZoomScale), maxZoomScale)
    }

    private func fittedImageSize(_ imageSize: CGSize, in containerSize: CGSize) -> CGSize {
        guard imageSize.width > 0,
              imageSize.height > 0,
              containerSize.width > 0,
              containerSize.height > 0 else {
            return containerSize
        }

        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        return CGSize(
            width: imageSize.width * scale,
            height: imageSize.height * scale
        )
    }

    private func displayedImageSize(in containerSize: CGSize) -> CGSize {
        guard let cgImage else { return containerSize }
        let fitted = fittedImageSize(
            CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)),
            in: containerSize
        )
        return CGSize(
            width: fitted.width * displayedZoomScale,
            height: fitted.height * displayedZoomScale
        )
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .updating($gestureMagnification) { value, magnitude, _ in
                magnitude = value
            }
            .onEnded { value in
                zoomScale = clampedZoom(zoomScale * value)
            }
    }

    private var zoomControls: some View {
        HStack(spacing: 8) {
            Button {
                zoomScale = clampedZoom(zoomScale - zoomStep)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.plain)
            .disabled(zoomScale <= minZoomScale)

            Button {
                zoomScale = 1
            } label: {
                Text(zoomPercentageText)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .frame(minWidth: 48)
            }
            .buttonStyle(.plain)

            Button {
                zoomScale = clampedZoom(zoomScale + zoomStep)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.plain)
            .disabled(zoomScale >= maxZoomScale)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .modifier(PopupGlass(cornerRadius: 15))
    }

    private func toggleQuickZoom() {
        if zoomScale > 1.01 {
            zoomScale = 1
        } else {
            zoomScale = 2
        }
    }

    @MainActor
    private func loadImage(request: String, pixelBounds: CGSize) async {
        guard !Task.isCancelled else { return }
        let itemID = item.uniqueId
        let cacheKey = request as NSString
        if let cached = ClipboardImagePreviewCache.image(forKey: cacheKey) {
            loadedImage = (itemID, cached, pixelBounds)
            return
        }
        if let loadedImage, loadedImage.itemID == itemID,
           let loadedBounds = loadedImage.pixelBounds,
           loadedBounds.width >= pixelBounds.width, loadedBounds.height >= pixelBounds.height {
            return
        }

        if cgImage == nil {
            let quickPixelSize = Int(min(512, max(pixelBounds.width, pixelBounds.height)))
            let saved = await item.loadSavedHistoryImageThumbnail(maxPixelSize: quickPixelSize)
            guard !Task.isCancelled else { return }
            if let saved { loadedImage = (itemID, saved, nil) }
        }

        let gate = ClipItemThumbnailDecodeGate.shared
        guard await gate.acquire(priority: .userInitiated, bypassFastScroll: true) else { return }
        defer { gate.release() }
        guard !Task.isCancelled else { return }

        let result = await item.loadHistoryImageThumbnail(fitting: pixelBounds, prefersOriginal: true)
        guard !Task.isCancelled else { return }
        guard let result else {
            unavailableRequest = request
            return
        }

        let image = result.image
        let isOriginal = result.sourceSize != nil
        if !isOriginal, let current = loadedImage, current.itemID == itemID,
           current.pixelBounds != nil || max(current.image.width, current.image.height) > max(image.width, image.height) {
            return
        }

        loadedImage = (itemID, image, isOriginal ? pixelBounds : nil)
        if isOriginal {
            ClipboardImagePreviewCache.setImage(image, forKey: cacheKey)
        }
    }
}

struct TransparencyCheckerboardBackground: View {
    @Environment(\.displayScale) private var displayScale
    private static let squareSize: CGFloat = 12
    private static var tileByScale: [CGFloat: CGImage] = [:]

    static func clearCache() {
        tileByScale.removeAll()
    }

    private static func tile(scale: CGFloat) -> CGImage? {
        if let cached = tileByScale[scale] { return cached }
        let side = max(8, Int((squareSize * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: side * 2,
                  height: side * 2,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 0.92, green: 0.92, blue: 0.92, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side * 2, height: side * 2))
        ctx.setFillColor(CGColor(srgbRed: 0.82, green: 0.82, blue: 0.82, alpha: 1))
        // Matches `(row + column).isMultiple(of: 2)` with top-left alternate square.
        ctx.fill(CGRect(x: 0, y: side, width: side, height: side))
        ctx.fill(CGRect(x: side, y: 0, width: side, height: side))
        guard let image = ctx.makeImage() else { return nil }
        if tileByScale.count >= 4 { tileByScale.removeAll() }
        tileByScale[scale] = image
        return image
    }

    var body: some View {
        if let tile = Self.tile(scale: displayScale) {
            Image(decorative: tile, scale: displayScale)
                .resizable(resizingMode: .tile)
                .interpolation(.none)
        }
    }
}

enum ClipboardImagePreviewCache {
    /// Stores raw pixel data (`Pixels`) instead of `CGImage` so Core Animation releases GPU textures
    /// as soon as the preview disappears, capped strictly at 8 MB (down from 96 MB).
    private static let cache: NSCache<NSString, ClipItemCardCache.Pixels> = {
        let cache = NSCache<NSString, ClipItemCardCache.Pixels>()
        cache.countLimit = 4
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    static func image(forKey key: NSString) -> CGImage? {
        cache.object(forKey: key)?.makeImage()
    }

    static func setImage(_ image: CGImage, forKey key: NSString) {
        let pixels = ClipItemCardCache.Pixels(image)
        cache.setObject(pixels, forKey: key, cost: pixels.cost)
    }

    static func removeAll() {
        cache.removeAllObjects()
    }
}
