// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

extension ClipItemCardView {

    var imageThumbnailPixelBounds: CGSize {
        let previewWidth = effectiveCardSize - 2 * Const.space8
        // The header, footer spacing, and two bottom paddings bound the image height.
        let previewHeight = effectiveCardSize - Const.cardHeaderSize - 3 * Const.space4
        // Round up in small steps so dragging the panel edge does not decode on every point.
        let pixelStep: CGFloat = 32
        func bucketedPixels(_ points: CGFloat) -> CGFloat {
            max(1, (points * displayScale / pixelStep).rounded(.up)) * pixelStep
        }
        return CGSize(width: bucketedPixels(previewWidth), height: bucketedPixels(previewHeight))
    }

    func hasImageThumbnail(fitting pixelBounds: CGSize) -> Bool {
        guard let requestSize = imageThumbnail?.requestSize else { return false }
        return requestSize.width >= pixelBounds.width && requestSize.height >= pixelBounds.height
    }

    var thumbnailMaxPixelSize: Int {
        // Keep this cheap; use main screen scale if available.
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let maxPoint = max(effectiveCardSize, Const.cardContentSize)
        return max(64, Int(maxPoint * scale))
    }

    @MainActor
    func prefetchHeavyAssetsIfNeeded(imagePixelBounds: CGSize?) async {
        checkMissingFileIfNeeded()
        if item.isMissingFile {
            return
        }
        switch item.itemType {
        case .image:
            guard let imagePixelBounds else { return }
            await loadImageThumbnailIfNeeded(fitting: imagePixelBounds)
            guard !Task.isCancelled, imageFileSizeText == nil else { return }
            await loadImageFileSizeIfNeeded()
        case .text, .code:
            await loadBase64ThumbnailIfNeeded()
        default:
            break
        }
    }

    static let imageFileSizeUnavailableSentinel = -1

    @MainActor
    func resetImageStateIfNeeded() {
        guard imageStateItemID != item.uniqueId else { return }
        imageStateItemID = item.uniqueId
        imageThumbnail = nil
        imageDimensionText = nil
        imageThumbnailLoadID = nil
        imageFileSizeText = nil
        isImageFileSizeLoading = false
    }

    @MainActor
    func resetBase64ThumbnailStateIfNeeded() {
        guard base64StateItemID != item.uniqueId else { return }
        base64StateItemID = item.uniqueId
        base64Thumbnail = nil
        didAttemptBase64Decode = false
        isBase64ThumbnailLoading = false
    }

    @MainActor
    func loadImageFileSizeIfNeeded() async {
        guard item.itemType == .image else { return }

        let cacheKey = ("img-size:" + item.uniqueId) as NSString
        if let cached = ClipItemCardCache.imageFileSizeCache.object(forKey: cacheKey) {
            let value = cached.intValue
            imageFileSizeText = value >= 0 ? Self.formatFileSize(value) : "—"
            return
        }

        guard !isImageFileSizeLoading else { return }
        isImageFileSizeLoading = true

        let targetId = item.uniqueId
        let isFileURL = item.pasteboardType == .fileURL
        let filePaths = item.normalizedFilePaths
        let blobPath = item.blobPath
        let inlineDataSize = item.data.count
        let isMissingFile = item.isMissingFile

        let bytes = await Task.detached(priority: .utility) { () -> Int? in
            if isMissingFile { return nil }
            if isFileURL { return Self.totalFileSize(for: filePaths) }
            if let blobPath { return Self.fileSize(at: blobPath) }
            if inlineDataSize > 0 { return inlineDataSize }
            return nil
        }.value

        guard targetId == imageStateItemID else { return }
        isImageFileSizeLoading = false

        if let bytes = bytes, bytes > 0 {
            ClipItemCardCache.imageFileSizeCache.setObject(NSNumber(value: bytes), forKey: cacheKey)
            imageFileSizeText = Self.formatFileSize(bytes)
        } else {
            ClipItemCardCache.imageFileSizeCache.setObject(
                NSNumber(value: Self.imageFileSizeUnavailableSentinel),
                forKey: cacheKey
            )
            imageFileSizeText = "—"
        }
    }

    nonisolated static func fileSize(at path: String) -> Int? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.intValue
    }

    nonisolated static func totalFileSize(for paths: [String]) -> Int? {
        guard !paths.isEmpty else { return nil }
        var total = 0
        var found = false
        for path in paths {
            if let size = fileSize(at: path) {
                total += size
                found = true
            }
        }
        return found ? total : nil
    }

    static func formatFileSize(_ bytes: Int) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        } else if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024)
        } else if bytes < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
        } else {
            return String(format: "%.1f GB", Double(bytes) / 1024 / 1024 / 1024)
        }
    }

    @MainActor
    func checkMissingFileIfNeeded() {
        guard item.pasteboardType == .fileURL else { return }
        guard !item.isMissingFile else { return }
        if item.isFileMissingOnDisk() {
            DeckDataStore.shared.markMissingFileItem(item)
        }
    }

    @MainActor
    func loadImageThumbnailIfNeeded(fitting pixelBounds: CGSize) async {
        guard !hasImageThumbnail(fitting: pixelBounds) else { return }

        let cacheKey = "img:\(item.uniqueId):\(Int(pixelBounds.width))x\(Int(pixelBounds.height))" as NSString
        if let cached = ClipItemCardCache.thumbnailCache.object(forKey: cacheKey) {
            imageThumbnail = (pixelBounds, cached)
            imageDimensionText = Self.formatPixelSize(item.cachedHistoryImageDimensions)
            return
        }

        let loadID = UUID()
        imageThumbnailLoadID = loadID
        defer {
            if imageThumbnailLoadID == loadID {
                imageThumbnailLoadID = nil
            }
        }

        let gate = ClipItemThumbnailDecodeGate.shared
        guard await gate.acquire() else { return }
        defer { Task { await gate.release() } }
        guard !Task.isCancelled else { return }

        let thumbnail = await item.loadHistoryImageThumbnail(fitting: pixelBounds)
        guard !Task.isCancelled, imageThumbnailLoadID == loadID, let thumbnail else { return }
        let image = thumbnail.image
        if !thumbnail.satisfiesRequest, let current = imageThumbnail?.image,
           max(current.width, current.height) > max(image.width, image.height) { return }

        if thumbnail.satisfiesRequest {
            ClipItemCardCache.thumbnailCache.setObject(
                image,
                forKey: cacheKey,
                cost: image.bytesPerRow * image.height
            )
        }
        imageThumbnail = (thumbnail.satisfiesRequest ? pixelBounds : nil, image)
        if let sourceSize = thumbnail.sourceSize ?? item.cachedHistoryImageDimensions {
            imageDimensionText = Self.formatPixelSize(sourceSize)
        }
    }

    @MainActor
    func loadBase64ThumbnailIfNeeded() async {
        resetBase64ThumbnailStateIfNeeded()

        // Base64 detection is relatively expensive; never run it repeatedly for the same item.
        guard !didAttemptBase64Decode else { return }

        let cacheKey = ("b64:" + item.uniqueId) as NSString
        if let cached = ClipItemCardCache.thumbnailCache.object(forKey: cacheKey) {
            base64Thumbnail = cached
            return
        }

        // IMPORTANT: do NOT do any heavy string work on the main actor.
        // Large clipboard text (e.g. 1M+ chars) can otherwise freeze panel open/close.
        // The gate reads at most the first ~800 characters, so the in-memory head
        // decides it exactly; the full text is loaded only for a likely image.
        let length = item.contentLength
        let maxBytes = Const.maxBase64ImageBytes

        guard Self.shouldAttemptBase64ImageDecode(item.listText, contentLength: length, maxBytes: maxBytes) else {
            return
        }
        let text = item.searchText

        didAttemptBase64Decode = true

        isBase64ThumbnailLoading = true
        let maxPixel = thumbnailMaxPixelSize

        let dataTask = Task.detached(priority: .utility) {
            Self.extractBase64ImageData(from: text, contentLength: length, maxBytes: maxBytes)
        }
        let data = await withTaskCancellationHandler(operation: {
            await dataTask.value
        }, onCancel: {
            dataTask.cancel()
        })

        if Task.isCancelled {
            isBase64ThumbnailLoading = false
            return
        }

        guard let data else {
            isBase64ThumbnailLoading = false
            return
        }

        let cgImageTask = Task.detached(priority: .utility) {
            Self.downsampledCGImage(from: data, maxPixelSize: maxPixel)
        }
        let cgImage = await withTaskCancellationHandler(operation: {
            await cgImageTask.value
        }, onCancel: {
            cgImageTask.cancel()
        })

        if Task.isCancelled {
            isBase64ThumbnailLoading = false
            return
        }

        isBase64ThumbnailLoading = false

        if let cgImage {
            ClipItemCardCache.thumbnailCache.setObject(
                cgImage,
                forKey: cacheKey,
                cost: cgImage.bytesPerRow * cgImage.height
            )
        }
        base64Thumbnail = cgImage
    }

    /// Extremely cheap, conservative pre-check to avoid spawning a detached task
    /// for the ~99.9% of text items that are obviously not a base64 image.
    ///
    /// We intentionally keep this logic in sync with `extractBase64ImageData` but without
    /// allocating or decoding anything.
    nonisolated static func shouldAttemptBase64ImageDecode(_ text: String, contentLength: Int, maxBytes: Int) -> Bool {
        // Too small to be a meaningful image payload.
        guard contentLength >= 256 else { return false }

        // Hard cap: we never attempt to decode payloads that couldn't possibly fit within the configured limit.
        let maxBase64Chars = (maxBytes * 4) / 3 + 1024
        guard contentLength <= maxBase64Chars else { return false }

        // Fast path: data URL prefix.
        if quickLooksLikeDataImagePrefix(text) {
            return true
        }

        // Heuristic path: long, base64-like payload (avoid trying on normal short text).
        guard contentLength > 4096 else { return false }

        let start = firstNonWhitespaceIndex(in: text, maxScan: 256) ?? text.startIndex
        let head = text[start...]
        guard sampleLooksLikeBase64(head, sampleLimit: 512) else { return false }

        let estimatedBytes = (contentLength * 3) / 4
        return estimatedBytes <= maxBytes
    }

    /// Very conservative base64 image probe:
    /// - must fail fast (especially for very long text)
    /// - must run on a background thread (so opening/closing the panel is not blocked)
    /// - must be bounded (decoded data <= maxBase64ImageBytes)
    nonisolated static func extractBase64ImageData(from text: String, contentLength: Int, maxBytes: Int) -> Data? {
        // Too small to be a meaningful image payload.
        guard contentLength >= 256 else { return nil }

        // We never attempt to decode payloads that couldn't possibly fit within the configured limit.
        // base64 decoded bytes ~= chars * 3/4 (ignoring whitespace).
        let maxBase64Chars = (maxBytes * 4) / 3 + 1024
        guard contentLength <= maxBase64Chars else {
            // Still allow a quick "data:image" prefix check (cheap), but we will reject by size anyway.
            // Returning nil early avoids scanning huge normal text (e.g. SQL dumps).
            if !quickLooksLikeDataImagePrefix(text) {
                return nil
            }
            // Even if it looks like a data URL, it exceeds our size cap.
            return nil
        }

        // 1) Common data URL pattern: data:image/png;base64,XXXX
        if let data = decodeDataURLIfPresent(text, contentLength: contentLength, maxBytes: maxBytes) {
            return data
        }

        // 2) Heuristic: long, base64-like payload (avoid trying on normal text).
        //    NOTE: Conservative by design.
        guard contentLength > 4096 else { return nil }

        // Quick sample check on the first chunk only.
        let start = firstNonWhitespaceIndex(in: text, maxScan: 256) ?? text.startIndex
        let head = text[start...]
        guard sampleLooksLikeBase64(head, sampleLimit: 2048) else { return nil }

        // Estimate decoded bytes before doing any real decode.
        let estimatedBytes = (contentLength * 3) / 4
        guard estimatedBytes <= maxBytes else { return nil }

        guard let data = Data(base64Encoded: text, options: [.ignoreUnknownCharacters]) else { return nil }
        return data.count <= maxBytes ? data : nil
    }

    nonisolated static func quickLooksLikeDataImagePrefix(_ text: String) -> Bool {
        let start = firstNonWhitespaceIndex(in: text, maxScan: 128) ?? text.startIndex
        return text[start...].hasPrefix("data:image")
    }

    nonisolated static func decodeDataURLIfPresent(_ text: String, contentLength: Int, maxBytes: Int) -> Data? {
        let start = firstNonWhitespaceIndex(in: text, maxScan: 128) ?? text.startIndex
        let head = text[start...]
        guard head.hasPrefix("data:image") else { return nil }

        // The comma separating metadata and payload should appear very early.
        let headerSlice = head.prefix(1024)
        guard let comma = headerSlice.firstIndex(of: ",") else { return nil }
        let base64Start = head.index(after: comma)

        // Approximate size check using the known total length (avoid O(n) count traversal).
        let prefixLen = text.distance(from: text.startIndex, to: base64Start)
        let approxB64Chars = max(0, contentLength - prefixLen)
        let estimatedBytes = (approxB64Chars * 3) / 4
        guard estimatedBytes <= maxBytes else { return nil }

        let b64 = String(text[base64Start...])
        guard let data = Data(base64Encoded: b64, options: [.ignoreUnknownCharacters]) else { return nil }
        return data.count <= maxBytes ? data : nil
    }

    nonisolated static func firstNonWhitespaceIndex(in text: String, maxScan: Int) -> String.Index? {
        var idx = text.startIndex
        var remaining = maxScan
        while idx < text.endIndex, remaining > 0 {
            if !text[idx].isWhitespace {
                return idx
            }
            idx = text.index(after: idx)
            remaining -= 1
        }
        return nil
    }

    nonisolated static func sampleLooksLikeBase64(_ text: Substring, sampleLimit: Int) -> Bool {
        var checked = 0
        for scalar in text.unicodeScalars {
            if checked >= sampleLimit { break }
            let v = scalar.value
            switch v {
            case 65...90, 97...122, 48...57, 43, 47, 61, 45, 95, 9, 10, 13, 32:
                break
            default:
                return false
            }
            checked += 1
        }
        return checked >= 128
    }

    nonisolated static func formatPixelSize(_ size: CGSize?) -> String? {
        guard let size, size.width > 0, size.height > 0 else { return nil }
        return "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }

    nonisolated static func imagePixelSize(from source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
            return nil
        }
        return CGSize(width: CGFloat(truncating: width), height: CGFloat(truncating: height))
    }

    nonisolated static func downsampledImage(from data: Data, maxPixelSize: Int) -> ImageDecodeResult? {
        return autoreleasepool {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let pixelSize = imagePixelSize(from: source)

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize)
        ] as CFDictionary

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
        return ImageDecodeResult(image: image, pixelSize: pixelSize)
        }
    }

    nonisolated static func downsampledImage(from url: URL, maxPixelSize: Int) -> ImageDecodeResult? {
        return autoreleasepool {
        if url.isFileURL, !FileManager.default.fileExists(atPath: url.path) {
            return nil
        }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let pixelSize = imagePixelSize(from: source)

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize)
        ] as CFDictionary

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
        return ImageDecodeResult(image: image, pixelSize: pixelSize)
        }
    }

    nonisolated static func downsampledCGImage(from data: Data, maxPixelSize: Int) -> CGImage? {
        downsampledImage(from: data, maxPixelSize: maxPixelSize)?.image
    }

    nonisolated static func downsampledCGImage(from url: URL, maxPixelSize: Int) -> CGImage? {
        downsampledImage(from: url, maxPixelSize: maxPixelSize)?.image
    }

    func cachedIcon(for path: String) -> NSImage {
        let key = path as NSString
        if let cached = ClipItemCardCache.iconCache.object(forKey: key) {
            return cached
        }
        let icon = IconCache.shared.icon(forFile: path)
        ClipItemCardCache.iconCache.setObject(icon, forKey: key)
        return icon
    }
}
