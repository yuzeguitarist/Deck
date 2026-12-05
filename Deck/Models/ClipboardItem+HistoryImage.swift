// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation
import UniformTypeIdentifiers
import QuickLookThumbnailing
import PDFKit
import ImageIO

extension ClipboardItem {
    struct HistoryImageThumbnail: Sendable {
        let image: CGImage
        let sourceSize: CGSize?
        let satisfiesRequest: Bool
        let isPreferredSavedPreview: Bool
    }

    struct HistoryImageThumbnailInput: Sendable {
        let fileURLImagePath: String?
        let blobPath: String?
        let previewData: Data?
        let originalData: Data?
    }

    func loadSavedHistoryImageThumbnail(maxPixelSize: Int) async -> CGImage? {
        guard let previewData, !previewData.isEmpty else { return nil }
        let bounds = CGSize(width: maxPixelSize, height: maxPixelSize)
        return await Self.decodeSavedHistoryImageThumbnail(previewData, fitting: bounds, requiresFullSize: false)?.image
    }

    func loadHistoryImageThumbnail(maxPixelSize: Int, prefersOriginal: Bool = false) async -> HistoryImageThumbnail? {
        await loadHistoryImageThumbnail(
            fitting: CGSize(width: maxPixelSize, height: maxPixelSize), prefersOriginal: prefersOriginal
        )
    }

    func historyImageData() async -> Data? {
        if hasFullData { return data }
        if let historyImageDataLoader { return await historyImageDataLoader() }
        // An in-memory entry may supply its own main-actor loader.
        let original = loadFullData()
        return hasFullData ? original : nil
    }

    func historyImageFilePath() async -> String? {
        if let primaryFilePath { return primaryFilePath }
        // A legacy row may keep its file paths in the deferred payload.
        guard !hasFullData, let bytes = await historyImageData(), !Task.isCancelled,
              let paths = String(data: bytes, encoding: .utf8) else { return nil }
        let entries = Self.parseClipboardFilePaths(paths)
        guard let first = entries.first else { return nil }
        analysisLock.withLock {
            cachedFilePaths = entries
            cachedNormalizedFilePaths = nil
            cachedImageOCRText = nil
        }
        return Self.normalizeFilePath(first)
    }

    @concurrent nonisolated static func readHistoryImageDimensions(
        filePath: String? = nil, blobPath: String? = nil, data: Data? = nil
    ) async -> CGSize? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            let source: CGImageSource?
            if let filePath {
                source = CGImageSourceCreateWithURL(URL(fileURLWithPath: filePath) as CFURL, options)
            } else if let bytes = data ?? blobPath.flatMap({ BlobStorage.loadForBackgroundThumbnail(path: $0) }) {
                source = CGImageSourceCreateWithData(bytes as CFData, options)
            } else {
                return nil
            }
            return source.flatMap(historyImageSourceProperties)?.size
        }
    }

    @concurrent nonisolated static func decodeSavedHistoryImageThumbnail(
        _ data: Data,
        fitting pixelBounds: CGSize,
        requiresFullSize: Bool
    ) async -> HistoryImageThumbnail? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
            return historyImageThumbnail(
                from: source, fitting: pixelBounds, isOriginal: false, requiresFullSize: requiresFullSize
            )
        }
    }

    @concurrent nonisolated static func decodeHistoryImageThumbnail(
        _ input: HistoryImageThumbnailInput,
        fitting pixelBounds: CGSize,
        prefersOriginal: Bool
    ) async -> HistoryImageThumbnail? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary

            if let path = input.fileURLImagePath, FileManager.default.fileExists(atPath: path) {
                let url = URL(fileURLWithPath: path)
                if let source = CGImageSourceCreateWithURL(url as CFURL, options),
                   let thumbnail = historyImageThumbnail(from: source, fitting: pixelBounds, isOriginal: true) {
                    return thumbnail
                }
                // ImageIO supports some file formats through a data source only.
                if !Task.isCancelled, let bytes = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                   let source = CGImageSourceCreateWithData(bytes as CFData, options),
                   let thumbnail = historyImageThumbnail(from: source, fitting: pixelBounds, isOriginal: true) {
                    return thumbnail
                }
            }

            let preview = input.previewData.flatMap { CGImageSourceCreateWithData($0 as CFData, options) }
            if !prefersOriginal, let preview,
               let thumbnail = historyImageThumbnail(
                   from: preview, fitting: pixelBounds, isOriginal: false, requiresFullSize: true
               ) {
                return thumbnail
            }

            guard !Task.isCancelled else { return nil }
            let original = input.originalData ?? input.blobPath.flatMap { BlobStorage.loadForBackgroundThumbnail(path: $0) }
            if let original, let source = CGImageSourceCreateWithData(original as CFData, options),
               let thumbnail = historyImageThumbnail(from: source, fitting: pixelBounds, isOriginal: true) {
                return thumbnail
            }
            return preview.flatMap { historyImageThumbnail(from: $0, fitting: pixelBounds, isOriginal: false) }
        }
    }

    nonisolated private static func historyImageThumbnail(
        from source: CGImageSource,
        fitting pixelBounds: CGSize,
        isOriginal: Bool,
        requiresFullSize: Bool = false
    ) -> HistoryImageThumbnail? {
        guard !Task.isCancelled, CGImageSourceGetCount(source) > 0 else { return nil }
        let properties = historyImageSourceProperties(source)
        let maximum = max(pixelBounds.width, pixelBounds.height)
        let target: CGFloat
        if let size = properties?.orientedSize {
            let scale = min(pixelBounds.width / size.width, pixelBounds.height / size.height)
            target = min(maximum, max(size.width, size.height) * scale)
        } else {
            target = maximum
        }
        let maxPixelSize = max(1, Int(target.rounded(.up)))
        if requiresFullSize {
            guard let size = properties?.size, max(size.width, size.height) >= CGFloat(maxPixelSize) else { return nil }
        }
        guard let image = downsampledCGImage(from: source, maxPixelSize: maxPixelSize) else { return nil }
        return HistoryImageThumbnail(
            image: image,
            sourceSize: isOriginal ? properties?.size : nil,
            satisfiesRequest: isOriginal || requiresFullSize || max(image.width, image.height) >= maxPixelSize,
            isPreferredSavedPreview: !isOriginal && requiresFullSize
        )
    }

    nonisolated private static func historyImageSourceProperties(_ source: CGImageSource) -> (size: CGSize, orientedSize: CGSize)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0 else { return nil }
        let size = CGSize(width: CGFloat(truncating: width), height: CGFloat(truncating: height))
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let orientedSize = (5...8).contains(orientation) ? CGSize(width: size.height, height: size.width) : size
        return (size, orientedSize)
    }

    nonisolated private static func downsampledCGImage(from data: Data, maxPixelSize: Int) -> CGImage? {
        return autoreleasepool {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        return downsampledCGImage(from: source, maxPixelSize: maxPixelSize)
        }
    }

    nonisolated private static func downsampledCGImage(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize)
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
    }

    /// Same strategy as `generateThumbnailFromFile(path:)`: ImageIO only (no AppKit main-thread assumption).
    /// Order: URL + IfAbsent -> URL + Always (same as `downsampledCGImage(from:)`) -> read mapped into Data and decode (some formats behave differently with URL vs Data sources).
    nonisolated static func cgImageThumbnailFromFileURL(_ url: URL, maxPixelSize: Int) -> CGImage? {
        return autoreleasepool {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        let maxPx = max(1, maxPixelSize)
        let optionsIfAbsent: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPx
        ]
        if let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
           let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, optionsIfAbsent as CFDictionary) {
            return cg
        }
        let optionsAlways: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPx
        ]
        if let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
           let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, optionsAlways as CFDictionary) {
            return cg
        }
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        return downsampledCGImage(from: data, maxPixelSize: maxPixelSize)
        }
    }
}
