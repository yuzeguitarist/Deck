// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuickLookThumbnailing

extension ClipboardItem {
    func resolveFigmaPayload() -> (payload: FigmaClipboardPayload?, shouldCache: Bool) {
        guard isUnsupported else { return (nil, true) }
        if !hasFullData {
            let now = CFAbsoluteTimeGetCurrent()
            analysisLock.lock()
            let lastAttempt = figmaPayloadLastAttempt
            if now - lastAttempt < 0.5 {
                analysisLock.unlock()
                return (nil, false)
            }
            figmaPayloadLastAttempt = now
            analysisLock.unlock()
        }
        guard let payloadData = resolvedData(), !payloadData.isEmpty else {
            log.debug("Figma payload: empty data (id=\(id ?? -1), uniqueId=\(uniqueId))")
            return (nil, false)
        }
        let isFullData = hasFullData
        if let payload = UnsupportedPasteboardPayload.decode(from: payloadData) {
            if payload.items.isEmpty {
                log.debug("Figma payload: no items (id=\(id ?? -1))")
                return (nil, isFullData)
            }

            if let extracted = Self.extractFigmaPayload(from: payload.items, id: id) {
                return (extracted, true)
            }

            log.debug("Figma payload: no figma marker in HTML (id=\(id ?? -1))")
            return (nil, isFullData)
        }

        log.debug("Figma payload: decode failed, trying plist fallback (id=\(id ?? -1), size=\(payloadData.count))")
        if let extracted = Self.extractFigmaPayloadFromPlistFallback(payloadData, id: id) {
            log.debug("Figma payload: parsed via plist fallback (id=\(id ?? -1))")
            return (extracted, true)
        }

        log.debug("Figma payload: plist fallback failed (id=\(id ?? -1), size=\(payloadData.count))")
        return (nil, isFullData)
    }

    private static func extractFigmaPayload(
        from items: [UnsupportedPasteboardItem],
        id: Int64?
    ) -> FigmaClipboardPayload? {
        for item in items {
            guard let html = item.htmlString(), !html.isEmpty else { continue }
            if let payload = buildFigmaPayload(
                from: html,
                sourceURLData: item.dataByType["org.chromium.source-url"],
                pasteboardTypes: item.types,
                id: id
            ) {
                return payload
            }
        }
        return nil
    }

    private static func extractFigmaPayloadFromPlistFallback(
        _ data: Data,
        id: Int64?
    ) -> FigmaClipboardPayload? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: Any],
              let items = dict["items"] as? [[String: Any]] else {
            return nil
        }

        for item in items {
            let dataByType = item["dataByType"] as? [String: Any] ?? [:]
            let stringByType = item["stringByType"] as? [String: Any] ?? [:]
            let html = decodeHTMLFromAny(stringByType["public.html"])
                ?? decodeHTMLFromAny(dataByType["public.html"])
            guard let html, !html.isEmpty else { continue }
            let sourceURLData = decodeDataFromAny(dataByType["org.chromium.source-url"])
            let types = (item["types"] as? [String])
                ?? Array(Set(dataByType.keys).union(stringByType.keys)).sorted()
            if let payload = buildFigmaPayload(
                from: html,
                sourceURLData: sourceURLData,
                pasteboardTypes: types,
                id: id
            ) {
                return payload
            }
        }
        return nil
    }

    private static func buildFigmaPayload(
        from html: String,
        sourceURLData: Data?,
        pasteboardTypes: [String],
        id: Int64?
    ) -> FigmaClipboardPayload? {
        guard let figmaBase64 = extractHTMLMarker("figma", from: html) else {
            log.debug("Figma payload: figma marker not found or extract failed (id=\(id ?? -1))")
            return nil
        }
        let figmetaBase64 = extractHTMLMarker("figmeta", from: html)
        let meta: FigmaClipboardMeta?
        if let figmetaBase64 {
            meta = decodeFigmaMeta(figmetaBase64)
        } else {
            meta = nil
        }
        let sourceURL = decodeStringFromData(sourceURLData)
        log.debug("Figma payload: parsed (id=\(id ?? -1), fileKey=\(meta?.fileKey ?? ""), pasteID=\(meta?.pasteID ?? -1))")
        return FigmaClipboardPayload(
            html: html,
            figmaBase64: figmaBase64,
            figmetaBase64: figmetaBase64,
            meta: meta,
            sourceURL: sourceURL,
            pasteboardTypes: pasteboardTypes
        )
    }

    private static func decodeDataFromAny(_ value: Any?) -> Data? {
        if let data = value as? Data { return data }
        if let data = value as? NSData { return data as Data }
        return nil
    }

    private static func decodeHTMLFromAny(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        guard let data = decodeDataFromAny(value) else { return nil }
        if let text = decodeStringFromData(data) { return text }
        let lossy = String(decoding: data, as: UTF8.self)
        return lossy.isEmpty ? nil : lossy
    }

    private static func extractHTMLMarker(_ name: String, from html: String) -> String? {
        let startMarker = "(\(name))"
        let endMarker = "(/\(name))"

        guard let startRange = html.range(of: startMarker) else { return nil }
        guard let endRange = html.range(of: endMarker, range: startRange.upperBound..<html.endIndex) else { return nil }

        let payload = html[startRange.upperBound..<endRange.lowerBound]
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed)
    }

    private static func decodeFigmaMeta(_ base64: String) -> FigmaClipboardMeta? {
        let cleaned = base64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: cleaned) else { return nil }
        return try? JSONDecoder().decode(FigmaClipboardMeta.self, from: data)
    }

    nonisolated static func decodeStringFromData(_ data: Data?) -> String? {
        guard let data else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .utf16) { return text }
        if let text = String(data: data, encoding: .utf16LittleEndian) { return text }
        if let text = String(data: data, encoding: .utf16BigEndian) { return text }
        return nil
    }

    struct TextFallbackPayload {
        let pasteboardType: PasteboardType
        let data: Data
        let previewData: Data?
        let searchText: String
        let contentLength: Int
        let mode: String
    }

    struct PasteboardItemReader {
        nonisolated let types: [PasteboardType]
        nonisolated(unsafe) let dataForType: (PasteboardType) -> Data?
        nonisolated(unsafe) let stringForType: (PasteboardType) -> String?

        nonisolated init(
            types: [PasteboardType],
            dataForType: @escaping (PasteboardType) -> Data?,
            stringForType: @escaping (PasteboardType) -> String?
        ) {
            self.types = types
            self.dataForType = dataForType
            self.stringForType = stringForType
        }

        nonisolated func data(forType type: PasteboardType) -> Data? {
            dataForType(type)
        }

        nonisolated func string(forType type: PasteboardType) -> String? {
            stringForType(type)
        }
    }

    enum TextFallbackResolution {
        case payload(TextFallbackPayload)
        case figmaMarker
        case none
    }

    private nonisolated static let utf16FallbackTypes: [PasteboardType] = [
        NSPasteboard.PasteboardType(rawValue: "public.utf16-external-plain-text"),
        NSPasteboard.PasteboardType(rawValue: "public.utf16-plain-text")
    ]

    private nonisolated static let genericTextFallbackExcludedTypes: Set<PasteboardType> = [
        .string, .rtf, .rtfd, .flatRTFD, .html, .pdf, .fileURL,
        .microsoftObjectLink, .microsoftLinkSource,
        .universalClipboard, .autoGenerated, .source, .transient, .modified, .concealed,
        .linkPresentationMetadata, .customWebKitPasteboardData, .customChromiumWebData,
        .chromiumSourceUrl, .chromiumSourceToken, .notesRichText, .fromMaccy
    ]

    nonisolated static func resolveTextFallbackPayload(
        from item: NSPasteboardItem,
        filteredTypes: Set<PasteboardType>
    ) -> TextFallbackResolution {
        let reader = PasteboardItemReader(
            types: item.types,
            dataForType: { item.data(forType: $0) },
            stringForType: { item.string(forType: $0) }
        )
        return resolveTextFallbackPayload(from: reader, filteredTypes: filteredTypes)
    }

    nonisolated static func resolveTextFallbackPayload(
        from item: PasteboardSnapshot.Item,
        filteredTypes: Set<PasteboardType>
    ) -> TextFallbackResolution {
        let reader = PasteboardItemReader(
            types: item.pasteboardTypes,
            dataForType: { item.data(forType: $0) },
            stringForType: { item.string(forType: $0) }
        )
        return resolveTextFallbackPayload(from: reader, filteredTypes: filteredTypes)
    }

    nonisolated static func resolveTextFallbackPayload(
        from item: PasteboardItemReader,
        filteredTypes: Set<PasteboardType>
    ) -> TextFallbackResolution {
        let htmlResult = resolveHTMLTextPayload(from: item)
        switch htmlResult {
        case .payload:
            return htmlResult
        case .figmaMarker:
            return .figmaMarker
        case .none:
            break
        }

        if let utf16Payload = resolveUTF16PlainText(from: item) {
            return .payload(utf16Payload)
        }

        if let genericPayload = resolveGenericTextPayload(from: item, filteredTypes: filteredTypes) {
            return .payload(genericPayload)
        }

        return .none
    }

    nonisolated private static func resolveHTMLTextPayload(from item: PasteboardItemReader) -> TextFallbackResolution {
        let htmlString = item.string(forType: .html) ?? decodeStringFromData(item.data(forType: .html))
        guard let htmlString else { return .none }
        guard !htmlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .none }

        if containsFigmaMarker(in: htmlString) {
            return .figmaMarker
        }

        let htmlData = item.data(forType: .html) ?? htmlString.data(using: .utf8)
        if let htmlData,
           let attributed = NSAttributedString(html: htmlData, documentAttributes: nil) {
            let rawText = attributed.string
            guard !normalizedPlainText(rawText).isEmpty else { return .none }

            if let rtfData = attributed.toData(with: .rtf) {
                let previewData = makePreviewData(from: attributed, type: .rtf)
                return .payload(
                    TextFallbackPayload(
                        pasteboardType: .rtf,
                        data: rtfData,
                        previewData: previewData,
                        searchText: rawText,
                        contentLength: attributed.length,
                        mode: "html->rtf"
                    )
                )
            }

            if let plainPayload = makePlainTextPayload(rawText, mode: "html->string") {
                return .payload(plainPayload)
            }
            return .none
        }

        if let plainPayload = makePlainTextPayload(htmlString, mode: "html-source-string") {
            return .payload(plainPayload)
        }

        return .none
    }

    nonisolated private static func resolveUTF16PlainText(from item: PasteboardItemReader) -> TextFallbackPayload? {
        for type in utf16FallbackTypes {
            if let text = item.string(forType: type),
               let payload = makePlainTextPayload(text, mode: "utf16-string:\(type.rawValue)") {
                return payload
            }

            if let data = item.data(forType: type),
               let text = decodeStringFromData(data),
               let payload = makePlainTextPayload(text, mode: "utf16-data:\(type.rawValue)") {
                return payload
            }
        }
        return nil
    }

    nonisolated private static func resolveGenericTextPayload(
        from item: PasteboardItemReader,
        filteredTypes: Set<PasteboardType>
    ) -> TextFallbackPayload? {
        for type in item.types where filteredTypes.contains(type) {
            if genericTextFallbackExcludedTypes.contains(type) { continue }
            if type.isImage() || type.isFile() { continue }

            guard let utType = UTType(type.rawValue), utType.conforms(to: .text) else { continue }

            if let text = item.string(forType: type),
               let payload = makePlainTextPayload(text, mode: "text-uti-string:\(type.rawValue)") {
                return payload
            }

            if let text = decodeStringFromData(item.data(forType: type)),
               let payload = makePlainTextPayload(text, mode: "text-uti-data:\(type.rawValue)") {
                return payload
            }
        }

        return nil
    }

    nonisolated private static func makePlainTextPayload(_ text: String, mode: String) -> TextFallbackPayload? {
        guard !normalizedPlainText(text).isEmpty else { return nil }
        guard let data = text.data(using: .utf8) else { return nil }

        let attributed = NSAttributedString(string: text)
        let previewData = makePreviewData(from: attributed, type: .string)
        return TextFallbackPayload(
            pasteboardType: .string,
            data: data,
            previewData: previewData,
            searchText: text,
            contentLength: attributed.length,
            mode: mode
        )
    }

    func replacingPlainText(_ text: String) -> ClipboardItem {
        let attributed = NSAttributedString(string: text)
        return ClipboardItem(
            pasteboardType: .string,
            data: Data(text.utf8),
            previewData: Self.makePreviewData(from: attributed, type: .string),
            timestamp: timestamp,
            appPath: appPath,
            appName: appName,
            sourceAnchor: sourceAnchor,
            searchText: text,
            contentLength: attributed.length,
            tagId: tagId,
            isTemporary: isTemporary,
            receivedFromLAN: receivedFromLAN,
            id: id
        )
    }

    nonisolated private static func makePreviewData(from attributed: NSAttributedString, type: PasteboardType) -> Data? {
        let previewAttr = attributed.length > 250
            ? attributed.attributedSubstring(from: NSRange(location: 0, length: 250))
            : attributed
        return previewAttr.toData(with: type)
    }

    nonisolated private static func containsFigmaMarker(in html: String) -> Bool {
        let lower = html.lowercased()
        return lower.contains("(figma)") || lower.contains("(/figma)")
    }
}
