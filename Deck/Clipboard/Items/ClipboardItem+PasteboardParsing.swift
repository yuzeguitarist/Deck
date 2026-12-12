// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension ClipboardItem {
    nonisolated static func parseSnapshotPayload(_ snapshot: PasteboardSnapshot) -> ParsedPayload? {
        guard let item = snapshot.firstItem else { return nil }

        let filteredTypes = Self.filteredPasteboardTypes(from: item.pasteboardTypes)

        guard let type = PasteboardType.supportedTypes.first(where: { filteredTypes.contains($0) }) else {
            let rawTypes = item.types.joined(separator: ",")
            switch Self.resolveTextFallbackPayload(from: item, filteredTypes: filteredTypes) {
            case .payload(let payload):
                log.debug("Creating item with text fallback [\(payload.mode)] types: [\(rawTypes)]")
                return ParsedPayload(
                    pasteboardTypeRaw: payload.pasteboardType.rawValue,
                    data: payload.data,
                    previewData: payload.previewData,
                    timestamp: snapshot.timestamp,
                    appPath: snapshot.appPath,
                    appName: snapshot.appName,
                    searchText: payload.searchText,
                    contentLength: payload.contentLength,
                    itemType: Self.detectItemType(
                        pasteboardType: payload.pasteboardType,
                        searchText: payload.searchText,
                        contentLength: payload.contentLength,
                        filePaths: []
                    )
                )
            case .figmaMarker:
                log.debug("Text fallback aborted for Figma marker types: [\(rawTypes)]")
                return nil
            case .none:
                break
            }

            if let imageData = snapshot.fallbackImageData {
                let previewData = Self.generatePreviewThumbnailData(from: imageData)
                return ParsedPayload(
                    pasteboardTypeRaw: PasteboardType.png.rawValue,
                    data: imageData,
                    previewData: previewData,
                    timestamp: snapshot.timestamp,
                    appPath: snapshot.appPath,
                    appName: snapshot.appName,
                    searchText: "",
                    contentLength: imageData.count,
                    itemType: .image
                )
            }
            return nil
        }

        var resolvedType = type
        log.debug("Creating item with type: \(type.rawValue)")

        let plainTextCandidate = item.string(forType: .string)
        let hasPlainTextCandidate = (type == .rtf || type == .rtfd || type == .flatRTFD)
            && plainTextCandidate.map { !Self.normalizedPlainText($0).isEmpty } == true

        var content: Data?
        var filePaths: [String] = []
        if type == .publicURL {
            let urlString = item.string(forType: .publicURL)
                ?? Self.decodeStringFromData(item.data(forType: .publicURL))
                ?? plainTextCandidate

            guard let urlString, !urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            resolvedType = .string
            content = urlString.data(using: .utf8) ?? Data()
        } else if (type == .rtfd || type == .flatRTFD),
                  hasPlainTextCandidate,
                  let plainData = plainTextCandidate?.data(using: .utf8) {
            resolvedType = .string
            content = plainData
        } else if type.isFile() {
            filePaths = Self.filePaths(from: snapshot, item: item)
            guard !filePaths.isEmpty else { return nil }

            log.debug("Captured file URLs (count=\(filePaths.count))")
            let filePathsString = filePaths.joined(separator: "\n")
            content = filePathsString.data(using: .utf8) ?? Data()
        } else {
            content = item.data(forType: type)
            if content == nil, type.isImage(), let imageData = snapshot.fallbackImageData {
                resolvedType = .png
                content = imageData
            }
            // Tools such as PixPin put only uncompressed TIFF on the pasteboard; one screenshot can be tens of MB (#176).
            if let raw = content, resolvedType == .tiff || resolvedType == .bmp,
               let png = Self.pngDataIfSmaller(fromRaster: raw) {
                resolvedType = .png
                content = png
            }
        }

        guard let content = content else { return nil }

        var previewData: Data?
        var length = content.count
        var searchText = ""

        if resolvedType == .string {
            // Fast path for plain UTF-8 text: avoid ObjC NSAttributedString creation,
            // attribute dictionaries, and UTF-8 re-encoding on every clipboard copy.
            let decodedText = String(data: content, encoding: .utf8) ?? ""
            let trimmedText = Self.normalizedPlainText(decodedText)
            guard !trimmedText.isEmpty else { return nil }

            let utf16Length = decodedText.utf16.count
            length = utf16Length
            searchText = decodedText
            if utf16Length > 250 {
                let utf16End = decodedText.utf16.index(decodedText.utf16.startIndex, offsetBy: 250)
                if let scalarEnd = utf16End.samePosition(in: decodedText.unicodeScalars) {
                    previewData = Data(decodedText[..<scalarEnd].utf8)
                } else {
                    previewData = (decodedText as NSString).substring(to: 250).data(using: .utf8)
                }
            } else {
                previewData = content
            }
        } else if resolvedType.isText() {
            let attributedString: NSAttributedString
            if (resolvedType == .rtf || resolvedType == .rtfd || resolvedType == .flatRTFD),
               hasPlainTextCandidate {
                attributedString = NSAttributedString(string: plainTextCandidate ?? "")
            } else {
                attributedString = NSAttributedString(with: content, type: resolvedType) ?? NSAttributedString()
            }
            let trimmedText = Self.normalizedPlainText(attributedString.string)

            if trimmedText.isEmpty,
               (resolvedType == .rtf || resolvedType == .rtfd),
               let imageData = Self.imageDataFromAttributedString(attributedString) {
                let previewData = Self.generatePreviewThumbnailData(from: imageData)
                return ParsedPayload(
                    pasteboardTypeRaw: PasteboardType.png.rawValue,
                    data: imageData,
                    previewData: previewData,
                    timestamp: snapshot.timestamp,
                    appPath: snapshot.appPath,
                    appName: snapshot.appName,
                    searchText: "",
                    contentLength: imageData.count,
                    itemType: .image
                )
            }

            guard !trimmedText.isEmpty else { return nil }

            if resolvedType == .rtf || resolvedType == .rtfd || resolvedType == .flatRTFD {
                previewData = nil
            } else {
                let previewAttr = attributedString.length > 250
                    ? attributedString.attributedSubstring(from: NSMakeRange(0, 250))
                    : attributedString
                previewData = previewAttr.toData(with: resolvedType)
            }
            length = attributedString.length
            searchText = attributedString.string
        } else if resolvedType.isFile() {
            searchText = Self.searchTextForFilePaths(filePaths)
        }

        return ParsedPayload(
            pasteboardTypeRaw: resolvedType.rawValue,
            data: content,
            previewData: previewData,
            timestamp: snapshot.timestamp,
            appPath: snapshot.appPath,
            appName: snapshot.appName,
            searchText: searchText,
            contentLength: length,
            itemType: Self.detectItemType(
                pasteboardType: resolvedType,
                searchText: searchText,
                contentLength: length,
                filePaths: filePaths
            )
        )
    }

    static func filePaths(from pasteboard: NSPasteboard, item: NSPasteboardItem) -> [String] {
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [NSURL] {
            let paths = urls.compactMap { $0.path }.filter { !$0.isEmpty }
            if !paths.isEmpty {
                return paths
            }
        }

        if let urlString = item.string(forType: .fileURL),
           let path = resolveFilePathToken(urlString) {
            return [path]
        }

        if let data = item.data(forType: .fileURL),
           let urlString = String(data: data, encoding: .utf8) {
            let paths = Self.splitNewlineSeparated(urlString)
                .compactMap { resolveFilePathToken($0) }
            if !paths.isEmpty {
                return paths
            }
        }

        return []
    }

    nonisolated static func filePaths(from snapshot: PasteboardSnapshot, item: PasteboardSnapshot.Item) -> [String] {
        if !snapshot.fileURLPaths.isEmpty {
            return snapshot.fileURLPaths
        }

        if let urlString = item.string(forType: .fileURL),
           let path = resolveFilePathToken(urlString) {
            return [path]
        }

        if let data = item.data(forType: .fileURL),
           let urlString = String(data: data, encoding: .utf8) {
            let paths = Self.splitNewlineSeparated(urlString)
                .compactMap { resolveFilePathToken($0) }
            if !paths.isEmpty {
                return paths
            }
        }

        return []
    }

    nonisolated private static func resolveFilePathToken(_ token: String) -> String? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return normalizeFilePath(trimmed)
    }

    private nonisolated static let microsoftSourcePrefix = "com.microsoft.ole.source."

    nonisolated static func filteredPasteboardTypes(from types: [PasteboardType]) -> Set<PasteboardType> {
        var filtered = Set(types)
        filtered = filtered.filter { !$0.rawValue.hasPrefix(microsoftSourcePrefix) }

        if filtered.contains(.microsoftLinkSource) && filtered.contains(.microsoftObjectLink) {
            filtered.subtract([.microsoftLinkSource, .microsoftObjectLink, .pdf])
        }

        return filtered
    }

    /// Same strings as `components(separatedBy: "\n")`, including empty pieces and carriage returns.
    nonisolated static func splitNewlineSeparated(_ text: String) -> [String] {
        var parts: [String] = []
        var chunk: [UInt8] = []
        var buffer = text
        buffer.withUTF8 { raw in
            chunk.reserveCapacity(64)
            for index in 0..<raw.count {
                let byte = raw[index]
                if byte == 10 {
                    parts.append(String(decoding: chunk, as: UTF8.self))
                    chunk.removeAll(keepingCapacity: true)
                } else {
                    chunk.append(byte)
                }
            }
        }
        parts.append(String(decoding: chunk, as: UTF8.self))
        return parts
    }

    nonisolated static func normalizedPlainText(_ text: String) -> String {
        var needsStrip = false
        for scalar in text.unicodeScalars {
            if scalar == "\u{FFFC}" || scalar == "\u{200B}" || scalar == "\u{FEFF}" {
                needsStrip = true
                break
            }
        }
        if !needsStrip {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var scalars: [Unicode.Scalar] = []
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if scalar == "\u{FFFC}" || scalar == "\u{200B}" || scalar == "\u{FEFF}" { continue }
            scalars.append(scalar)
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func normalizedCustomTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        var hasBreak = false
        for scalar in title.unicodeScalars {
            if scalar == "\n" || scalar == "\r" {
                hasBreak = true
                break
            }
        }
        let single: String
        if !hasBreak {
            single = title
        } else {
            var scalars: [Unicode.Scalar] = []
            scalars.reserveCapacity(title.unicodeScalars.count)
            var pendingCR = false
            for scalar in title.unicodeScalars {
                if pendingCR {
                    pendingCR = false
                    if scalar == "\n" {
                        scalars.append(" ")
                        continue
                    }
                    scalars.append(" ")
                }
                if scalar == "\r" {
                    pendingCR = true
                    continue
                }
                if scalar == "\n" {
                    scalars.append(" ")
                    continue
                }
                scalars.append(scalar)
            }
            if pendingCR { scalars.append(" ") }
            single = String(String.UnicodeScalarView(scalars))
        }
        let trimmed = single.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func imageDataFromPasteboard(_ pasteboard: NSPasteboard) -> Data? {
        guard let image = NSImage(pasteboard: pasteboard) else { return nil }
        return pngData(from: image)
    }

    nonisolated static func imageDataFromAttributedString(_ attributedString: NSAttributedString) -> Data? {
        var foundImage: NSImage?

        attributedString.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attributedString.length), options: []) { value, _, stop in
            guard let attachment = value as? NSTextAttachment else { return }

            if let image = attachment.image {
                foundImage = image
                stop.pointee = true
                return
            }

            if let fileWrapper = attachment.fileWrapper {
                if let data = fileWrapper.regularFileContents,
                   let image = NSImage(data: data) {
                    foundImage = image
                    stop.pointee = true
                    return
                }

                if let wrappers = fileWrapper.fileWrappers {
                    for wrapper in wrappers.values {
                        if let data = wrapper.regularFileContents,
                           let image = NSImage(data: data) {
                            foundImage = image
                            stop.pointee = true
                            return
                        }
                    }
                }
            }
        }

        guard let image = foundImage else { return nil }
        return pngData(from: image)
    }

    /// Losslessly converts an uncompressed bitmap (TIFF/BMP) to PNG; replaces the original only if it gets smaller.
    nonisolated static func pngDataIfSmaller(fromRaster data: Data) -> Data? {
        guard let rep = NSBitmapImageRep(data: data),
              let png = rep.representation(using: .png, properties: [:]),
              !png.isEmpty, png.count < data.count else { return nil }
        return png
    }

    nonisolated private static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}
