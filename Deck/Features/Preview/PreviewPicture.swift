// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// What a picture preview shows: the picture of a clip, or one of several files that were copied together.
enum PreviewPicture {
    case clip(ClipboardItem)
    case file(String)

    var id: String {
        switch self {
        case .clip(let item): item.uniqueId
        case .file(let path): path
        }
    }

    /// The picture that the card shows, which is there at once.
    @MainActor var onCard: CGImage? {
        switch self {
        case .clip(let item): ClipboardImagePreviewCache.cardImage(of: item.uniqueId)
        case .file: nil
        }
    }

    /// The size of the original, once it is known.
    @MainActor var originalSize: CGSize? {
        switch self {
        case .clip(let item): item.cachedHistoryImageDimensions
        case .file: nil
        }
    }

    /// A small picture that was stored with the clip.
    @MainActor func stored(maxPixelSize: Int) async -> CGImage? {
        switch self {
        case .clip(let item): await item.loadSavedHistoryImageThumbnail(maxPixelSize: maxPixelSize)
        case .file: nil
        }
    }

    @MainActor func original(fitting pixelBounds: CGSize) async -> ClipboardItem.HistoryImageThumbnail? {
        switch self {
        case .clip(let item):
            await item.loadHistoryImageThumbnail(fitting: pixelBounds, prefersOriginal: true)
        case .file(let path):
            await ClipboardItem.decodeHistoryImageThumbnail(
                .init(fileURLImagePath: path, blobPath: nil, previewData: nil, originalData: nil), fitting: pixelBounds, prefersOriginal: true
            )
        }
    }
}
