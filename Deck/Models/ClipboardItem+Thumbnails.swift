// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation
import UniformTypeIdentifiers
import QuickLookThumbnailing
import PDFKit
import ImageIO

extension ClipboardItem {
    private static let maxThumbnailSize: CGFloat = 400
    static let maxImageDataSize: Int = 100 * 1024 * 1024 // 100MB limit for direct loading

    /// Generates a first-page PDF thumbnail with QLThumbnailGenerator (used by the card UI)
    func pdfThumbnail(size: CGSize = CGSize(width: 400, height: 400), completion: @escaping (NSImage?) -> Void) {
        let requestSize = Self.normalizedPDFThumbnailRequestSize(size)

        if let cached = cachedPDFThumbnail,
           Self.pdfThumbnailSize(cachedPDFThumbnailSize, satisfies: requestSize) {
            completion(cached)
            return
        }

        guard let pdfPath = firstPDFPath else {
            completion(nil)
            return
        }
        guard FileManager.default.fileExists(atPath: pdfPath) else {
            completion(nil)
            return
        }

        let url = URL(fileURLWithPath: pdfPath)
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: requestSize,
            scale: NSScreen.main?.backingScaleFactor ?? 2.0,
            representationTypes: .thumbnail
        )

        Self.generatePDFThumbnailRepresentation(request: request, pdfPath: pdfPath, size: requestSize) { [weak self] image in
            self?.cachedPDFThumbnail = image
            self?.cachedPDFThumbnailSize = requestSize
            completion(image)
        }
    }

    /// Build the QuickLook callback outside the default MainActor isolation.
    ///
    /// `QLThumbnailGenerator` invokes its update handler on a private QuickLook queue. Under Swift 6
    /// default MainActor isolation, creating that handler inside `pdfThumbnail` makes the runtime
    /// assert before the handler body can hop back to the main queue. Keep the QuickLook callback
    /// nonisolated and perform all AppKit / observable-state work after dispatching to main.
    nonisolated private static func generatePDFThumbnailRepresentation(
        request: QLThumbnailGenerator.Request,
        pdfPath: String,
        size: CGSize,
        completion: @escaping (NSImage) -> Void
    ) {
        QLThumbnailGenerator.shared.generateRepresentations(for: request) { thumbnail, _, error in
            let imageBox = UncheckedSendable(thumbnail?.nsImage)
            let completionBox = UncheckedSendable(completion)
            let errorDescription = error?.localizedDescription

            DispatchQueue.main.async {
                if let image = imageBox.value {
                    completionBox.value(image)
                    return
                }

                log.debug("PDF thumbnail generation failed: \(errorDescription ?? "unknown")")
                // Fallback: use the system file icon
                let icon = IconCache.shared.icon(
                    forFile: pdfPath,
                    size: NSSize(width: size.width, height: size.height)
                )
                completionBox.value(icon)
            }
        }
    }

    func cachedPDFThumbnailImage(minimumSize: CGSize? = nil) -> NSImage? {
        guard let cachedPDFThumbnail else { return nil }

        if let minimumSize {
            let requestSize = Self.normalizedPDFThumbnailRequestSize(minimumSize)
            guard Self.pdfThumbnailSize(cachedPDFThumbnailSize, satisfies: requestSize) else { return nil }
        }

        return cachedPDFThumbnail
    }

    func clearTransientVisualCaches() {
        releaseLoadedSearchText()
        analysisLock.lock()
        cachedThumbnail = nil
        cachedPDFThumbnail = nil
        cachedPDFThumbnailSize = nil
        if cachedBase64Image != nil {
            cachedBase64Image = nil
            base64ImageChecked = false
        }
        analysisLock.unlock()
    }

    private static func normalizedPDFThumbnailRequestSize(_ size: CGSize) -> CGSize {
        CGSize(
            width: max(1, ceil(size.width)),
            height: max(1, ceil(size.height))
        )
    }

    private static func pdfThumbnailSize(_ cachedSize: CGSize?, satisfies requestSize: CGSize) -> Bool {
        guard let cachedSize else { return false }
        return cachedSize.width >= requestSize.width * 0.82 &&
            cachedSize.height >= requestSize.height * 0.82
    }
    
    func thumbnail() -> NSImage? {
        analysisLock.lock()
        if let cached = cachedThumbnail {
            analysisLock.unlock()
            return cached
        }
        analysisLock.unlock()

        guard itemType == .image else { return nil }

        if pasteboardType == .fileURL, let path = normalizedFilePaths.first {
            let thumb = generateThumbnailFromFile(path: path)
            analysisLock.lock()
            cachedThumbnail = thumb
            if let thumb { cachedImageSize = thumb.size }
            analysisLock.unlock()
            return thumb
        }

        guard pasteboardType.isImage() else { return nil }

        if let previewData, let image = NSImage(data: previewData) {
            analysisLock.lock()
            cachedThumbnail = image
            cachedImageSize = image.size
            analysisLock.unlock()
            return image
        }

        guard let payload = resolvedData() else { return nil }

        let image: NSImage?
        if payload.count > Self.maxImageDataSize {
            image = generateSafeThumbnailFromData(payload)
        } else {
            image = NSImage(data: payload)
        }

        analysisLock.lock()
        cachedThumbnail = image
        if let image { cachedImageSize = image.size }
        analysisLock.unlock()
        return image
    }

    func base64Image(maxBytes: Int = Const.maxBase64ImageBytes) -> NSImage? {
        analysisLock.lock()
        if base64ImageChecked {
            let cached = cachedBase64Image
            analysisLock.unlock()
            return cached
        }
        analysisLock.unlock()

        var result: NSImage? = nil
        defer {
            analysisLock.lock()
            cachedBase64Image = result
            base64ImageChecked = true
            analysisLock.unlock()
        }

        guard itemType == .text || itemType == .code || itemType == .richText else { return nil }
        let maxBase64Chars = (maxBytes * 4) / 3 + (maxBytes / 4) + 1024
        guard contentLength <= maxBase64Chars else { return nil }
        guard let payload = extractBase64ImagePayload(from: searchText, maxChars: maxBase64Chars) else { return nil }

        let normalized = normalizeBase64(payload)
        let estimatedBytes = normalized.count * 3 / 4
        guard estimatedBytes > 0 && estimatedBytes <= maxBytes else { return nil }

        guard let data = Data(base64Encoded: normalized, options: [.ignoreUnknownCharacters]),
              data.count <= maxBytes,
              let image = NSImage(data: data) else {
            return nil
        }

        result = image
        return image
    }
    
    private func generateThumbnailFromFile(path: String) -> NSImage? {
        return autoreleasepool {
        guard FileManager.default.fileExists(atPath: path) else {
            let ext = URL(fileURLWithPath: path).pathExtension
            let contentType = UTType(filenameExtension: ext) ?? .data
            let icon = NSWorkspace.shared.icon(for: contentType)
            icon.size = NSSize(width: Self.maxThumbnailSize, height: Self.maxThumbnailSize)
            return icon
        }
        let url = URL(fileURLWithPath: path)
        
        // First try: Use QuickLook thumbnail generator
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.maxThumbnailSize
        ]
        
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
           let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        
        // Fallback 1: Try NSImage directly
        if let image = NSImage(contentsOf: url)?.resizedSafely(maxSize: Self.maxThumbnailSize) {
            return image
        }
        
        // Fallback 2: Use system file icon (always works in sandbox)
        return IconCache.shared.icon(
            forFile: path,
            size: NSSize(width: Self.maxThumbnailSize, height: Self.maxThumbnailSize)
        )
        }
    }

    private func extractBase64ImagePayload(from text: String, maxChars: Int) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let payload: Substring
        if trimmed.hasPrefix("data:image/") {
            guard let commaRange = trimmed.range(of: ",") else { return nil }
            payload = trimmed[commaRange.upperBound...]
        } else {
            payload = trimmed[trimmed.startIndex...]
        }

        // Quick prefix probe: check only the first 16 non-whitespace base64 characters
        let prefixLimit = 16
        var prefix = ""
        prefix.reserveCapacity(prefixLimit)
        for scalar in payload.unicodeScalars {
            if scalar.properties.isWhitespace { continue }
            prefix.append(Character(scalar))
            if prefix.count >= prefixLimit { break }
        }

        let lowercased = prefix.lowercased()
        let looksLikeImageBase64 =
            lowercased.hasPrefix("ivborw0kggo") || // PNG
            lowercased.hasPrefix("/9j/") ||        // JPEG
            lowercased.hasPrefix("r0lgod") ||      // GIF
            lowercased.hasPrefix("uklgr")          // WebP
        guard looksLikeImageBase64 else { return nil }

        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=_-")
        var cleaned = String()
        cleaned.reserveCapacity(min(maxChars, 4096))
        var count = 0
        for scalar in payload.unicodeScalars {
            if scalar.properties.isWhitespace { continue }
            guard allowed.contains(scalar) else { return nil }
            count += 1
            if count > maxChars { return nil }
            cleaned.append(Character(scalar))
        }

        guard count >= 128 else { return nil }
        return cleaned
    }

    private func normalizeBase64(_ input: String) -> String {
        var normalized = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")

        let remainder = normalized.count % 4
        if remainder != 0 {
            normalized += String(repeating: "=", count: 4 - remainder)
        }

        return normalized
    }
    
    private func generateSafeThumbnailFromData(_ payload: Data) -> NSImage? {
        return autoreleasepool {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.maxThumbnailSize
        ]

        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(payload as CFData, sourceOptions),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
    }

    /// Generates a PNG list thumbnail from a disk image (including HEIC/RAW); avoids relying only on `CGImageSource` + URL, which fails for some formats.
    static func generatePreviewThumbnailDataFromImageFile(at url: URL, maxSize: CGFloat = 200) -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let cg = cgImageThumbnailFromFileURL(url, maxPixelSize: Int(maxSize)) else { return nil }
        let bitmapRep = NSBitmapImageRep(cgImage: cg)
        return bitmapRep.representation(using: .png, properties: [:])
    }

    /// iOS sync etc.: whether a file on disk is worth pre-generating `preview_data` for (reduces list queries' dependence on path decoding).
    static func shouldPregenerateListPreviewForFilesystemImage(at url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if Self.imageExtensions.contains(ext) { return true }
        if let t = UTType(filenameExtension: ext), t.conforms(to: .image) { return true }
        return false
    }

    /// Pre-generates thumbnail data for large images (stored as previewData in the database).
    /// Called at write time so reads do not have to decode large images.
    nonisolated static func generatePreviewThumbnailData(from imageData: Data, maxSize: CGFloat = 200) -> Data? {
        return autoreleasepool {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize
        ]

        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(imageData as CFData, sourceOptions),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
        return bitmapRep.representation(using: .png, properties: [:])
        }
    }

    nonisolated static func generatePreviewThumbnailDataAsync(from imageData: Data, maxSize: CGFloat = 200) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let result = generatePreviewThumbnailData(from: imageData, maxSize: maxSize)
                continuation.resume(returning: result)
            }
        }
    }
    
    func imageSize() -> CGSize? {
        analysisLock.lock()
        if let cached = cachedImageSize {
            analysisLock.unlock()
            return cached
        }
        analysisLock.unlock()

        guard itemType == .image else { return nil }

        var source: CGImageSource?

        if pasteboardType == .fileURL, let path = normalizedFilePaths.first {
            if FileManager.default.fileExists(atPath: path),
               let url = URL(string: "file://\(path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)") {
                source = CGImageSourceCreateWithURL(url as CFURL, nil)
            }
        } else if pasteboardType.isImage(), let payload = resolvedData() {
            source = CGImageSourceCreateWithData(payload as CFData, nil)
        }

        guard let source,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat else {
            return nil
        }

        let size = CGSize(width: width, height: height)
        analysisLock.lock()
        cachedImageSize = size
        analysisLock.unlock()
        return size
    }
}
