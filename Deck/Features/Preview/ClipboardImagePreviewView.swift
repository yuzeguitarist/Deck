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
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(.quaternary, lineWidth: 1)
        )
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
        if let cached = ClipboardImagePreviewCache.cgImage.object(forKey: cacheKey) {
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
        guard await gate.acquire(priority: .userInitiated) else { return }
        defer { Task { await gate.release() } }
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
            ClipboardImagePreviewCache.cgImage.setObject(
                image,
                forKey: cacheKey,
                cost: image.bytesPerRow * image.height
            )
        }
    }
}

struct TransparencyCheckerboardBackground: View {
    private let squareSize: CGFloat = 12
    private let baseColor = Color(nsColor: NSColor(calibratedWhite: 0.92, alpha: 1.0))
    private let alternateColor = Color(nsColor: NSColor(calibratedWhite: 0.82, alpha: 1.0))

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let square = max(8, squareSize)
            let columns = Int(ceil(size.width / square))
            let rows = Int(ceil(size.height / square))

            context.fill(Path(bounds), with: .color(baseColor))

            for row in 0...rows {
                for column in 0...columns where (row + column).isMultiple(of: 2) {
                    let rect = CGRect(
                        x: CGFloat(column) * square,
                        y: CGFloat(row) * square,
                        width: square,
                        height: square
                    )
                    context.fill(Path(rect), with: .color(alternateColor))
                }
            }
        }
    }
}

enum ClipboardImagePreviewCache {
    static let cgImage: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 16
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()
}
