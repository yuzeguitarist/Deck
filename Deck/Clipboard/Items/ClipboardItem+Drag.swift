// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuickLookThumbnailing

// MARK: - NSItemProvider support

extension ClipboardItem {
    func itemProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        
        switch itemType {
        case .text, .code, .url, .color:
            if let str = String(data: data, encoding: .utf8) {
                return NSItemProvider(object: str as NSString)
            }
        case .richText:
            let representationData = resolvedData()
            provider.registerDataRepresentation(
                forTypeIdentifier: pasteboardType.rawValue,
                visibility: .all,
                loadHandler: Self.makeDataRepresentationHandler(data: representationData)
            )
        case .image:
            let imageType = imagePasteboardType
            let representationData = resolvedData()
            provider.registerDataRepresentation(
                forTypeIdentifier: imageType.rawValue,
                visibility: .all,
                loadHandler: Self.makeDataRepresentationHandler(data: representationData)
            )
            if pasteboardType == .fileURL, let path = primaryFilePath {
                provider.suggestedName = URL(fileURLWithPath: path).lastPathComponent
            } else {
                provider.suggestedName = appName + "-" + timestamp.formattedDate()
            }
        case .file:
            if let paths = filePaths {
                for rawPath in paths {
                    let path = Self.normalizeFilePath(rawPath)
                    let fileURL = URL(fileURLWithPath: path)
                    let typeId = UTType(filenameExtension: fileURL.pathExtension)?.identifier ?? UTType.data.identifier
                    provider.registerFileRepresentation(
                        forTypeIdentifier: typeId,
                        fileOptions: [],
                        visibility: .all,
                        loadHandler: Self.makeFileRepresentationHandler(path: path, fileURL: fileURL)
                    )
                }
                if paths.count == 1 {
                    let filePath = Self.normalizeFilePath(paths[0])
                    let fileName = URL(fileURLWithPath: filePath).lastPathComponent
                    let baseName: String
                    if let dotIndex = fileName.lastIndex(of: "."), dotIndex != fileName.startIndex {
                        baseName = String(fileName[..<dotIndex])
                    } else {
                        baseName = fileName
                    }
                    provider.suggestedName = baseName
                }
            }
        }
        
        return provider
    }

    func dragItemProvider() -> NSItemProvider {
        switch itemType {
        case .image:
            return makeImageDragItemProvider()
        case .file:
            return makeFileDragItemProvider()
        case .color:
            return Self.makeTextDragItemProvider(content: searchText, suggestedName: "color", extension: "txt")
        default:
            let (baseName, ext) = SmartTextService.shared.generateSmartFilename(for: searchText)
            return Self.makeTextDragItemProvider(content: searchText, suggestedName: baseName, extension: ext)
        }
    }

    /// The item's files that exist, or a temporary file with its image.
    func filesForPaste() -> [URL] {
        if pasteboardType == .fileURL {
            return (filePaths ?? []).map { URL(fileURLWithPath: Self.normalizeFilePath($0)) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
        }
        return makeImageFile().map { [$0] } ?? []
    }

    private func makeImageDragItemProvider() -> NSItemProvider {
        guard let file = makeImageFile() else { return NSItemProvider() }
        // Offers the file's URL as well as the image. Video editors only take files.
        let provider = NSItemProvider(contentsOf: file) ?? NSItemProvider()
        // SwiftUI adds the image type's extension when it creates a file promise.
        provider.suggestedName = file.deletingPathExtension().lastPathComponent
        return provider
    }

    /// A temporary copy of the image for other apps.
    func makeImageFile() -> URL? {
        let sourceFileURL = existingImageFileURLForDrag()
        // A missing file's stored payload is its path, never image bytes.
        if pasteboardType == .fileURL, sourceFileURL == nil { return nil }
        let imageData = sourceFileURL == nil ? (resolvedData() ?? (data.isEmpty ? nil : data)) : nil
        let imageType = Self.dragImageType(
            from: imageData,
            fileURL: sourceFileURL,
            fallbackPasteboardType: imagePasteboardType
        )
        // Images that are pasted together were used in the same second.
        let filename = "image_\(timestamp)-\(id ?? 0).\(imageType.preferredFilenameExtension ?? "png")"

        do {
            if let sourceFileURL {
                return try TemporaryFileManager.shared.copyFile(
                    at: sourceFileURL,
                    filename: sourceFileURL.lastPathComponent.isEmpty ? filename : sourceFileURL.lastPathComponent
                )
            } else if let imageData {
                return try TemporaryFileManager.shared.writeData(imageData, filename: filename)
            }
        } catch {
            log.error("Failed to prepare an image file: \(error)")
        }
        return nil
    }

    private func existingImageFileURLForDrag() -> URL? {
        guard pasteboardType == .fileURL,
              let path = primaryFilePath,
              isFileURLImage else {
            return nil
        }
        let fileURL = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return fileURL
    }

    private func makeFileDragItemProvider() -> NSItemProvider {
        guard let paths = filePaths,
              let firstPath = paths.first else {
            return NSItemProvider()
        }

        let fileURL = URL(fileURLWithPath: Self.normalizeFilePath(firstPath))
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return NSItemProvider()
        }

        let provider = NSItemProvider(contentsOf: fileURL) ?? NSItemProvider()
        provider.suggestedName = fileURL.lastPathComponent
        return provider
    }

    /// A temporary file with the item's text for other apps.
    func makeTextFile() -> URL? {
        if itemType == .color { return Self.makeTextFile(content: searchText, suggestedName: "color", extension: "txt") }
        let (baseName, ext) = SmartTextService.shared.generateSmartFilename(for: searchText)
        return Self.makeTextFile(content: searchText, suggestedName: baseName, extension: ext)
    }

    private static func makeTextDragItemProvider(
        content: String,
        suggestedName: String,
        extension ext: String
    ) -> NSItemProvider {
        guard let file = makeTextFile(content: content, suggestedName: suggestedName, extension: ext) else { return NSItemProvider() }
        let provider = NSItemProvider(contentsOf: file) ?? NSItemProvider()
        provider.suggestedName = file.lastPathComponent
        return provider
    }

    private static func makeTextFile(content: String, suggestedName: String, extension ext: String) -> URL? {
        let cleanName = suggestedName
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t"))
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespaces)
        let safeName = cleanName.isEmpty ? "text" : String(cleanName.prefix(50))
        do {
            return try TemporaryFileManager.shared.writeText(content, filename: "\(safeName).\(ext)")
        } catch {
            log.error("Failed to prepare a text file: \(error)")
            return nil
        }
    }

    private static func dragImageType(
        from data: Data?,
        fileURL: URL?,
        fallbackPasteboardType: PasteboardType
    ) -> UTType {
        if let ext = fileURL?.pathExtension,
           !ext.isEmpty,
           let type = UTType(filenameExtension: ext),
           type.conforms(to: .image) {
            return type
        }
        if let data, let type = detectDragImageType(from: data) {
            return type
        }
        if let type = UTType(fallbackPasteboardType.rawValue),
           type.conforms(to: .image) {
            return type
        }
        return .png
    }

    private static func detectDragImageType(from data: Data) -> UTType? {
        guard data.count >= 8 else { return nil }

        return data.withUnsafeBytes { rawBuffer -> UTType? in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            guard bytes.count >= 8 else { return nil }

            // PNG: 89 50 4E 47 0D 0A 1A 0A
            if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
                return .png
            }
            // JPEG: FF D8 FF
            if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
                return .jpeg
            }
            // GIF: 47 49 46 38
            if bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 {
                return .gif
            }
            // WebP: "RIFF" .... "WEBP"
            if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46,
               bytes.count >= 12,
               bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
                return .webP
            }
            // TIFF: 49 49 2A 00 or 4D 4D 00 2A
            if (bytes[0] == 0x49 && bytes[1] == 0x49) || (bytes[0] == 0x4D && bytes[1] == 0x4D) {
                return .tiff
            }

            return nil
        }
    }

    private nonisolated static func makeDataRepresentationHandler(
        data: Data?
    ) -> @Sendable (@escaping @Sendable (Data?, Error?) -> Void) -> Progress? {
        { completion in
            let progress = Progress(totalUnitCount: 1)
            let progressBox = UncheckedSendable(progress)
            let completionBox = UncheckedSendable(completion)
            DispatchQueue.global(qos: .userInitiated).async {
                guard !progressBox.value.isCancelled else {
                    completionBox.value(nil, nil)
                    return
                }

                completionBox.value(data, nil)
                progressBox.value.completedUnitCount = 1
            }
            return progress
        }
    }

    private nonisolated static func makeFileRepresentationHandler(
        path: String,
        fileURL: URL
    ) -> @Sendable (@escaping @Sendable (URL?, Bool, Error?) -> Void) -> Progress? {
        { completion in
            let completionBox = UncheckedSendable(completion)
            DispatchQueue.global(qos: .userInitiated).async {
                if FileManager.default.fileExists(atPath: path) {
                    completionBox.value(fileURL, true, nil)
                } else {
                    let error = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)
                    completionBox.value(nil, false, error)
                }
            }
            return nil
        }
    }
}
