// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

struct ClipboardImagePreviewView: View {
    let picture: PreviewPicture

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    @State private var loadedImage: (itemID: String, image: CGImage, pixelBounds: CGSize?)?
    @State private var unavailableItemID: String?
    @State private var zoom: (itemID: String, scale: CGFloat)?
    @GestureState private var gestureMagnification: CGFloat = 1
    @State private var pictureFrame = CGRect.zero
    @State private var controlFrame = CGRect.zero
    @State private var isControlDark: Bool?
    @State private var isReadingText = false
    @State private var showsReading = false

    private static let zoomRange: ClosedRange<CGFloat> = 1...6
    private static let maximumDecodePixelSize = 4096
    /// The squares show around a picture that is not enlarged.
    private static let margin: CGFloat = 16
    private nonisolated static let space = "picture preview"

    private var zoomScale: CGFloat {
        zoom.flatMap { $0.itemID == picture.id ? $0.scale : nil } ?? 1
    }

    private func setZoom(_ scale: CGFloat) {
        zoom = (picture.id, clampedZoom(scale))
    }

    /// The picture to show now: the sharp one, else the one that the card shows, which is there at once.
    /// Until a picture that no card shows is read, the one before it stays, so switching never blinks.
    private func currentImage(request: String) -> (image: CGImage, isOfItem: Bool)? {
        if let loadedImage, loadedImage.itemID == picture.id { return (loadedImage.image, true) }
        if let ready = ClipboardImagePreviewCache.image(forKey: request as NSString) ?? picture.onCard {
            return (ready, true)
        }
        return unavailableItemID == picture.id ? nil : loadedImage.map { ($0.image, false) }
    }

    var body: some View {
        GeometryReader { geo in
            let decodeBounds = Self.pixelBounds(for: geo.size, scale: displayScale * quantizedZoomScale)
            let taskKey = Self.request(for: picture, pixelBounds: decodeBounds)
            let current = currentImage(request: taskKey)
            let size = current.map { displayedSize(of: $0.image, isOfItem: $0.isOfItem, in: geo.size) } ?? geo.size

            ZStack(alignment: .topTrailing) {
                TransparencyCheckerboardBackground()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                ScrollView([.horizontal, .vertical]) {
                    ZStack {
                        Color.clear
                            .frame(width: max(geo.size.width, size.width), height: max(geo.size.height, size.height))

                        if let current {
                            Image(decorative: current.image, scale: 1)
                                .resizable()
                                .interpolation(.high)
                                .antialiased(true)
                                .overlay {
                                    if current.isOfItem { ImageTextSelection(picture: picture, isReading: $isReadingText) }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: displayedZoomScale > 1.01 ? 0 : Const.smallRadius, style: .continuous))
                                .frame(width: size.width, height: size.height)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { pictureFrame = $0 }
                        } else if unavailableItemID == picture.id {
                            Image(systemName: "photo")
                                .font(.system(size: 28))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
                .scrollIndicators(displayedZoomScale > 1.01 ? .automatic : .never)
                .contentShape(Rectangle())
                .simultaneousGesture(magnificationGesture)
                .onTapGesture(count: 2) {
                    // A double click on text has selected a word.
                    if NSApp.currentEvent?.window.flatMap(ImageTextSelection.selectedText) == nil { setZoom(zoomScale > 1.01 ? 1 : 2) }
                }

                let isDark = isBackgroundDark(under: current?.image)
                PreviewZoomControl(scale: displayedZoomScale, range: Self.zoomRange, onChange: setZoom)
                    .environment(\.colorScheme, isDark ? .dark : .light)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { controlFrame = $0 }
                    .onChange(of: isDark, initial: true) { isControlDark = isDark }
                    .padding(12)

                if showsReading {
                    HStack(spacing: Const.space6) {
                        ProgressView().controlSize(.mini)
                        Text(String(localized: "正在识别文字…"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .modifier(PreviewGlassCapsule())
                    .environment(\.colorScheme, isDark ? .dark : .light)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            // Text is usually found at once. The first time, macOS prepares its recognition for up to a minute.
            .task(id: isReadingText) {
                showsReading = false
                guard isReadingText else { return }
                try? await Task.sleep(for: .seconds(1))
                showsReading = !Task.isCancelled
            }
            .coordinateSpace(name: Self.space)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transaction { $0.animation = nil }
            .task(id: taskKey, priority: .userInitiated) {
                await loadImage(request: taskKey, pixelBounds: decodeBounds)
            }
        }
    }

    /// Whether the glass control lies on something dark: on the picture, the squares around it, or both.
    private func isBackgroundDark(under image: CGImage?) -> Bool {
        let brightness = PictureBrightness.average(
            in: controlFrame, of: image.map { [($0, pictureFrame)] } ?? [],
            over: CheckerboardBackground.brightness(isDark: colorScheme == .dark)
        )
        return BackdropAppearanceClassifier.resolveDark(
            mode: .system, currentDark: isControlDark, systemDark: colorScheme == .dark, luma: brightness
        )
    }

    private var quantizedZoomScale: CGFloat {
        (zoomScale * 2).rounded(.up) / 2
    }

    private var displayedZoomScale: CGFloat {
        clampedZoom(zoomScale * gestureMagnification)
    }

    private static func request(for picture: PreviewPicture, pixelBounds: CGSize) -> String {
        "\(picture.id)|\(Int(pixelBounds.width))x\(Int(pixelBounds.height))"
    }

    private static func pixelBounds(for size: CGSize, scale: CGFloat) -> CGSize {
        let limit = CGFloat(maximumDecodePixelSize)
        return CGSize(
            width: min(max((size.width * scale).rounded(.up), 1), limit),
            height: min(max((size.height * scale).rounded(.up), 1), limit)
        )
    }

    private func clampedZoom(_ value: CGFloat) -> CGFloat {
        min(max(value, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

    private func displayedSize(of image: CGImage, isOfItem: Bool, in container: CGSize) -> CGSize {
        var shape = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        // The small picture of a card is rounded to whole pixels; the original's shape keeps the sharp one
        // from moving when it takes its place. A turned original has another shape than its picture.
        if isOfItem, let original = picture.originalSize, original.width > 0, original.height > 0,
           abs(original.width / original.height * shape.height / shape.width - 1) < 0.03 {
            shape = original
        }
        let room = CGSize(width: container.width - Self.margin * 2, height: container.height - Self.margin * 2)
        guard shape.width > 0, shape.height > 0, room.width > 0, room.height > 0 else { return container }
        let scale = min(room.width / shape.width, room.height / shape.height) * (isOfItem ? displayedZoomScale : 1)
        return CGSize(width: shape.width * scale, height: shape.height * scale)
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .updating($gestureMagnification) { value, magnitude, _ in
                magnitude = value
            }
            .onEnded { value in
                setZoom(zoomScale * value)
            }
    }

    /// Reads a picture for a preview of this size, which then has it at once.
    static func prepare(_ picture: PreviewPicture, for size: CGSize, displayScale: CGFloat) async {
        let bounds = pixelBounds(for: size, scale: displayScale)
        let request = request(for: picture, pixelBounds: bounds)
        if ClipboardImagePreviewCache.image(forKey: request as NSString) == nil { _ = await read(picture, request: request, pixelBounds: bounds) }
    }

    /// Outer nil if the picture is not wanted any more.
    private static func read(_ picture: PreviewPicture, request: String, pixelBounds: CGSize) async -> ClipboardItem.HistoryImageThumbnail?? {
        let gate = ClipItemThumbnailDecodeGate.shared
        guard await gate.acquire(priority: .userInitiated, isPreview: true) else { return .none }
        defer { gate.release() }
        guard !Task.isCancelled else { return .none }

        let result = await picture.original(fitting: pixelBounds)
        guard !Task.isCancelled else { return .none }
        if let result, result.sourceSize != nil { ClipboardImagePreviewCache.setImage(result.image, forKey: request as NSString) }
        return .some(result)
    }

    @MainActor
    private func loadImage(request: String, pixelBounds: CGSize) async {
        guard !Task.isCancelled else { return }
        let itemID = picture.id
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

        if loadedImage?.itemID != itemID {
            if let ready = picture.onCard {
                // Kept, so that the next picture follows this one and not the one before it.
                loadedImage = (itemID, ready, nil)
            } else {
                // The rows of the vertical list keep no picture that the preview could show at once.
                let saved = await picture.stored(maxPixelSize: Int(min(512, max(pixelBounds.width, pixelBounds.height))))
                guard !Task.isCancelled else { return }
                if let saved { loadedImage = (itemID, saved, nil) }
            }
        }

        guard let read = await Self.read(picture, request: request, pixelBounds: pixelBounds) else { return }
        guard let result = read else {
            unavailableItemID = itemID
            return
        }

        let image = result.image
        let isOriginal = result.sourceSize != nil
        if !isOriginal, let current = loadedImage, current.itemID == itemID,
           current.pixelBounds != nil || max(current.image.width, current.image.height) > max(image.width, image.height) {
            return
        }

        loadedImage = (itemID, image, isOriginal ? pixelBounds : nil)
    }
}

/// The same squares as behind the picture of a card.
struct TransparencyCheckerboardBackground: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let tile = CheckerboardBackground.tileImage(scale: displayScale, isDark: colorScheme == .dark) {
            Image(decorative: tile, scale: displayScale)
                .resizable(resizingMode: .tile)
                .interpolation(.none)
        }
    }
}

enum ClipboardImagePreviewCache {
    /// Stores raw pixel data (`Pixels`) instead of `CGImage` so Core Animation releases GPU textures
    /// as soon as the preview disappears. Room for the last few pictures, so going back is instant; all of
    /// it goes when the panel closes.
    private static let cache: NSCache<NSString, ClipItemCardCache.Pixels> = {
        let cache = NSCache<NSString, ClipItemCardCache.Pixels>()
        cache.countLimit = 8
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    /// The picture that the card of an item shows, copied once per item.
    private static var card: (itemID: String, image: CGImage)?

    static func cardImage(of itemID: String) -> CGImage? {
        if let card, card.itemID == itemID { return card.image }
        guard let image = CardSurfacePool.shared.copyPicture(of: itemID) else { return nil }
        card = (itemID, image)
        return image
    }

    static func image(forKey key: NSString) -> CGImage? {
        cache.object(forKey: key)?.makeImage()
    }

    static func setImage(_ image: CGImage, forKey key: NSString) {
        let pixels = ClipItemCardCache.Pixels(image)
        cache.setObject(pixels, forKey: key, cost: pixels.cost)
    }

    static func removeAll() {
        cache.removeAllObjects()
        card = nil
    }
}
