// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppIntents
import AppKit
import UniformTypeIdentifiers

extension MemOptBenchmark {
    @MainActor
    static func checkShortcutContent(manager: DeckSQLManager, storage: String) async throws {
        var failures: [String] = []
        func capture(_ type: NSPasteboard.PasteboardType, data: Data, file: URL? = nil) async throws -> Int64 {
            let snapshot = ClipboardItem.PasteboardSnapshot(
                items: [.init(types: [type.rawValue], dataByType: [type.rawValue: data], stringByType: [:])],
                fileURLPaths: file.map { [$0.path] } ?? [], fallbackImageData: nil,
                timestamp: Int64(Date().timeIntervalSince1970), appPath: "", appName: "Shortcuts", changeCount: 0
            )
            guard let payload = ClipboardItem.parseSnapshotPayload(snapshot) else { throw BenchError("capture failed") }
            let id = await manager.insert(item: ClipboardItem(parsedPayload: payload), scheduleSemanticEmbedding: false)
            guard id > 0 else { throw BenchError("Shortcuts fixture did not persist") }
            return id
        }

        let link = "https://example.org/article?chapter=3"
        let styled = NSAttributedString(string: link, attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
        let rtf = try styled.data(from: NSRange(location: 0, length: styled.length),
                                  documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        _ = try await capture(.rtf, data: rtf)
        let links = GetRecentURLs()
        links.count = 1
        if try await links.perform().value != [link] { failures.append("a formatted link lost its URL") }

        let file = URL(fileURLWithPath: storage).appendingPathComponent("receipt.jpg")
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 24,
                                            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let jpeg = bitmap.representation(using: .jpeg, properties: [:]) else { throw BenchError("JPEG fixture") }
        try jpeg.write(to: file)
        let id = try await capture(.fileURL, data: Data(file.absoluteString.utf8), file: file)
        let image = try await GetRecentImage().perform().value ?? nil
        if image?.data != jpeg || image?.type != .jpeg ||
            image.flatMap({ UTType(filenameExtension: ($0.filename as NSString).pathExtension) }) != .jpeg {
            failures.append("JPEG bytes, file type and filename disagree")
        }
        try FileManager.default.removeItem(at: file)
        if try await GetRecentImage().perform().value ?? nil != nil { failures.append("missing file returned an image") }
        if try await OCRFromClipboard().perform().value != String(localized: "无法读取图片数据。") {
            failures.append("file metadata was treated as OCR")
        }

        let recognized = "Amount due\n42.30"
        let indexed = ClipboardItem.searchTextForFilePaths([file.path]) + "\n" + recognized
        guard await manager.updateSearchText(id: id, searchText: indexed) else { throw BenchError("OCR fixture") }
        if try await OCRFromClipboard().perform().value != recognized { failures.append("OCR included its file path") }
        let url = URL(fileURLWithPath: storage).appendingPathComponent("shortcuts.json")
        let _: URL = try await withCheckedThrowingContinuation { continuation in
            DataExportService.shared.exportData(to: url) { continuation.resume(with: $0) }
        }
        await DeckDataStore.shared.clearAll()
        let _: Int = try await withCheckedThrowingContinuation { continuation in
            DataExportService.shared.importData(from: url) { continuation.resume(with: $0) }
        }
        if try await OCRFromClipboard().perform().value != recognized { failures.append("restored file lost its OCR") }
        if try await links.perform().value != [link] { failures.append("restored link lost its URL") }
        guard failures.isEmpty else { throw BenchError(failures.joined(separator: ", ")) }
    }
}
#endif
