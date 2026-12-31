// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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

    /// The original, in which text is looked for: small text is lost in a picture made for the preview.
    @MainActor func source() async -> OCRWorkerMessage.Source? {
        switch self {
        case .clip(let item) where item.pasteboardType == .fileURL: await item.historyImageFilePath().map { .file($0) }
        case .clip(let item):
            // A large picture is a file beside the database, encrypted if the history is.
            if let path = item.blobPath { await Self.storedFile(path).map { .data($0) } } else { await item.historyImageData().map { .data($0) } }
        case .file(let path): .file(path)
        }
    }

    @concurrent private nonisolated static func storedFile(_ path: String) async -> Data? {
        BlobStorage.loadForBackgroundThumbnail(path: path)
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
