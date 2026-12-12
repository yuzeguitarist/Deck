// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import ImageIO
import UniformTypeIdentifiers

extension ClipboardService {
    private static func isBinaryPasteboardType(_ type: NSPasteboard.PasteboardType) -> Bool {
        if type.isImage() || type == .pdf || type == .rtf || type == .rtfd || type == .flatRTFD || type == .deckUnsupported {
            return true
        }
        let raw = type.rawValue
        return raw.hasPrefix("com.apple.cocoa.pasteboard.")
            || raw == "com.apple.traditional-mac-plain-text"
            || raw.hasPrefix("com.apple.pict")
            || raw.hasPrefix("com.apple.icns")
    }

    private static func isUTF16PasteboardType(_ type: NSPasteboard.PasteboardType) -> Bool {
        let raw = type.rawValue
        return raw == "public.utf16-external-plain-text" || raw == "public.utf16-plain-text"
    }

    private static func isSmallTextLikeType(_ type: NSPasteboard.PasteboardType) -> Bool {
        let raw = type.rawValue
        return raw.contains("text")
            || raw.contains("html")
            || raw.contains("xml")
            || raw.contains("json")
            || raw.contains("url")
            || raw.contains("string")
            || raw.contains("figma")
            || raw == "org.nspasteboard.source"
    }

    func makePasteboardSnapshot(
        sourceApp: NSRunningApplication?,
        expectedChangeCount: Int? = nil,
        prefetchedItems: [NSPasteboardItem]? = nil,
        prefetchedPlainString: String? = nil
    ) -> ClipboardItem.PasteboardSnapshot? {
        let initialChangeCount = expectedChangeCount ?? pasteboard.changeCount
        if let expectedChangeCount, pasteboard.changeCount != expectedChangeCount {
            return nil
        }
        guard let pasteboardItems = prefetchedItems ?? pasteboard.pasteboardItems, !pasteboardItems.isEmpty else { return nil }

        let timestamp = Int64(Date().timeIntervalSince1970)
        let hasFileURLType = pasteboardItems.contains { item in
            item.types.contains { $0 == .fileURL || $0.rawValue == "NSFilenamesPboardType" }
        }
        let fileURLPaths: [String]
        if hasFileURLType {
            fileURLPaths = (pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [NSURL])?
                .compactMap { $0.path }
                .filter { !$0.isEmpty } ?? []
        } else {
            fileURLPaths = []
        }

        var firstPreferredType: PasteboardType?
        var payloadItems: [ClipboardItem.PasteboardSnapshot.Item] = []
        payloadItems.reserveCapacity(pasteboardItems.count)

        // Defensive snapshot limits: this is still on MainActor because NSPasteboard is UI-bound.
        var remainingUnsupportedBudget = 4 * 1024 * 1024
        let maxUnsupportedPerTypeBytes = 1 * 1024 * 1024

        for (itemIndex, item) in pasteboardItems.enumerated() {
            let types = item.types
            let rawTypes = types.map(\.rawValue)
            let filteredTypes = Set(types).filter { !$0.rawValue.hasPrefix("com.microsoft.ole.source.") }
            let preferredType = PasteboardType.supportedTypes.first(where: { filteredTypes.contains($0) })
            if itemIndex == 0 {
                firstPreferredType = preferredType
            }

            var dataByType: [String: Data] = [:]
            var stringByType: [String: String] = [:]
            dataByType.reserveCapacity(min(types.count, 8))
            stringByType.reserveCapacity(min(types.count, 4))

            for type in types where type != .universalClipboard {
                let raw = type.rawValue
                let isPrimaryParseType = type == preferredType ||
                    type == .string ||
                    type == .publicURL ||
                    type == .fileURL ||
                    type == .html ||
                    type == .tabularText ||
                    Self.isUTF16PasteboardType(type)

                if isPrimaryParseType {
                    if type == .string, itemIndex == 0, let prefetchedPlainString {
                        stringByType[raw] = prefetchedPlainString
                        dataByType[raw] = Data(prefetchedPlainString.utf8)
                        continue
                    }

                    if let data = item.data(forType: type) {
                        dataByType[raw] = data
                        if !Self.isBinaryPasteboardType(type) {
                            if Self.isUTF16PasteboardType(type) {
                                if let decoded = String(data: data, encoding: .utf16) {
                                    stringByType[raw] = decoded
                                } else if let fallback = item.string(forType: type) {
                                    stringByType[raw] = fallback
                                }
                            } else if let decoded = String(data: data, encoding: .utf8) {
                                stringByType[raw] = decoded
                            } else if let fallback = item.string(forType: type) {
                                stringByType[raw] = fallback
                            }
                        }
                    } else if !Self.isBinaryPasteboardType(type), let string = item.string(forType: type) {
                        stringByType[raw] = string
                    }
                    continue
                }

                // Preserve enough small private/text types for unsupported restore and Figma recovery.
                guard !Self.isBinaryPasteboardType(type), remainingUnsupportedBudget > 0 else { continue }
                guard let data = item.data(forType: type),
                      data.count <= maxUnsupportedPerTypeBytes,
                      data.count <= remainingUnsupportedBudget else {
                    continue
                }
                dataByType[raw] = data
                if Self.isSmallTextLikeType(type), let decoded = String(data: data, encoding: .utf8) {
                    stringByType[raw] = decoded
                }
                remainingUnsupportedBudget -= data.count
            }

            payloadItems.append(
                ClipboardItem.PasteboardSnapshot.Item(
                    types: rawTypes,
                    dataByType: dataByType,
                    stringByType: stringByType
                )
            )
        }

        let shouldCaptureImageFallback = firstPreferredType == nil || firstPreferredType?.isImage() == true
        let fallbackImageData: Data?
        if shouldCaptureImageFallback {
            let hasPrimaryImageData: Bool
            if let firstPreferredType,
               firstPreferredType.isImage(),
               let firstSnapshotItem = payloadItems.first {
                hasPrimaryImageData = firstSnapshotItem.dataByType[firstPreferredType.rawValue] != nil
            } else {
                hasPrimaryImageData = false
            }
            fallbackImageData = hasPrimaryImageData ? nil : Self.imageDataFromPasteboard(pasteboard)
        } else {
            fallbackImageData = nil
        }

        let finalChangeCount = pasteboard.changeCount
        if finalChangeCount != initialChangeCount {
            return nil
        }
        return ClipboardItem.PasteboardSnapshot(
            items: payloadItems,
            fileURLPaths: fileURLPaths,
            fallbackImageData: fallbackImageData,
            timestamp: timestamp,
            appPath: sourceApp?.bundleURL?.path ?? "",
            appName: sourceApp?.localizedName ?? "",
            changeCount: finalChangeCount
        )
    }

    private static func imageDataFromPasteboard(_ pasteboard: NSPasteboard) -> Data? {
        if let rawPNG = pasteboard.data(forType: .png), !rawPNG.isEmpty {
            return rawPNG
        }
        guard let image = NSImage(pasteboard: pasteboard),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination), mutableData.length > 0 else {
            return nil
        }
        return mutableData as Data
    }

    private func encodeUnsupportedPasteboardPayload(_ pasteboard: NSPasteboard, timestamp: Int64) -> Data? {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return nil }

        // Defensive snapshot limits: avoid serializing huge private types into memory.
        var remainingBudget = 4 * 1024 * 1024  // 4MB total
        let maxPerTypeBytes = 1 * 1024 * 1024  // 1MB per type

        var payloadItems: [UnsupportedPasteboardItem] = []
        payloadItems.reserveCapacity(items.count)

        for item in items {
            let types = item.types.map(\.rawValue)
            var dataByType: [String: Data] = [:]
            var stringByType: [String: String] = [:]

            for type in item.types {
                // Prefer strings: cheap and often enough to restore basic content.
                if let string = item.string(forType: type) {
                    let approxBytes = string.utf8.count
                    guard approxBytes <= maxPerTypeBytes, approxBytes <= remainingBudget else { continue }
                    stringByType[type.rawValue] = string
                    remainingBudget -= approxBytes
                    continue
                }

                // Skip image payloads to avoid huge memory spikes in "unsupported" path.
                if type.isImage() { continue }

                guard remainingBudget > 0 else { continue }

                if let data = item.data(forType: type) {
                    guard data.count <= maxPerTypeBytes, data.count <= remainingBudget else { continue }
                    dataByType[type.rawValue] = data
                    remainingBudget -= data.count
                }
            }

            if dataByType.isEmpty && stringByType.isEmpty { continue }

            payloadItems.append(
                UnsupportedPasteboardItem(
                    types: types,
                    dataByType: dataByType,
                    stringByType: stringByType
                )
            )
        }

        guard !payloadItems.isEmpty else { return nil }

        let payload = UnsupportedPasteboardPayload(
            version: 1,
            timestamp: timestamp,
            changeCount: pasteboard.changeCount,
            items: payloadItems
        )

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(payload)
    }

    private func encodeUnsupportedPasteboardPayload(_ snapshot: ClipboardItem.PasteboardSnapshot) -> Data? {
        var remainingBudget = 4 * 1024 * 1024
        let maxPerTypeBytes = 1 * 1024 * 1024

        let payloadItems = snapshot.items.compactMap { item -> UnsupportedPasteboardItem? in
            guard remainingBudget > 0 else { return nil }
            var dataByType: [String: Data] = [:]
            var stringByType: [String: String] = [:]

            for typeRaw in item.types {
                guard remainingBudget > 0 else { break }
                let pasteboardType = NSPasteboard.PasteboardType(typeRaw)

                if let string = item.stringByType[typeRaw] {
                    let approxBytes = string.utf8.count
                    if approxBytes <= maxPerTypeBytes, approxBytes <= remainingBudget {
                        stringByType[typeRaw] = string
                        remainingBudget -= approxBytes
                    }
                    continue
                }

                guard !pasteboardType.isImage(),
                      let data = item.dataByType[typeRaw],
                      data.count <= maxPerTypeBytes,
                      data.count <= remainingBudget else {
                    continue
                }
                dataByType[typeRaw] = data
                remainingBudget -= data.count
            }

            for (typeRaw, data) in item.dataByType where dataByType[typeRaw] == nil && stringByType[typeRaw] == nil {
                guard remainingBudget > 0 else { break }
                let pasteboardType = NSPasteboard.PasteboardType(typeRaw)
                guard !pasteboardType.isImage(),
                      data.count <= maxPerTypeBytes,
                      data.count <= remainingBudget else {
                    continue
                }
                dataByType[typeRaw] = data
                remainingBudget -= data.count
            }

            guard !dataByType.isEmpty || !stringByType.isEmpty else { return nil }
            return UnsupportedPasteboardItem(
                types: item.types,
                dataByType: dataByType,
                stringByType: stringByType
            )
        }
        guard !payloadItems.isEmpty else { return nil }

        let payload = UnsupportedPasteboardPayload(
            version: 1,
            timestamp: snapshot.timestamp,
            changeCount: snapshot.changeCount,
            items: payloadItems
        )

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(payload)
    }

    func restoreUnsupportedPasteboard(from data: Data, beforeWrite: () -> Void) -> Bool {
        guard let payload = UnsupportedPasteboardPayload.decode(from: data) else { return false }

        let restoredItems = payload.items.compactMap { payloadItem -> NSPasteboardItem? in
            let pasteboardItem = NSPasteboardItem()
            let typeOrder: [String]
            if payloadItem.types.isEmpty {
                typeOrder = Array(Set(payloadItem.dataByType.keys).union(payloadItem.stringByType.keys)).sorted()
            } else {
                typeOrder = payloadItem.types
            }

            var didSet = false
            for type in typeOrder {
                let pasteboardType = NSPasteboard.PasteboardType(type)
                if let data = payloadItem.dataByType[type] {
                    didSet = pasteboardItem.setData(data, forType: pasteboardType) || didSet
                    continue
                }
                if let string = payloadItem.stringByType[type] {
                    didSet = pasteboardItem.setString(string, forType: pasteboardType) || didSet
                }
            }

            return didSet ? pasteboardItem : nil
        }

        guard !restoredItems.isEmpty else { return false }
        beforeWrite()
        return pasteboard.writeObjects(restoredItems)
    }

    func makeUnsupportedItem(
        pasteboard: NSPasteboard,
        sourceApp: NSRunningApplication?,
        fallbackTypes: [String]
    ) -> ClipboardItem {
        let timestamp = Int64(Date().timeIntervalSince1970)
        let appPath = sourceApp?.bundleURL?.path ?? ""
        let appName = sourceApp?.localizedName ?? ""
        let message = NSLocalizedString("Deck 无法解析本剪贴板内容", comment: "Clipboard: unsupported content")

        let data: Data
        var searchText = message
        var contentLength = message.count
        if let payload = encodeUnsupportedPasteboardPayload(pasteboard, timestamp: timestamp) {
            data = payload
            if isFigmaUnsupportedPayload(payload) {
                searchText = ""
                contentLength = 0
            }
        } else {
            let rawTypes = pasteboard.pasteboardItems?
                .flatMap { $0.types.map(\.rawValue) } ?? fallbackTypes
            let types = Array(Set(rawTypes)).sorted()
            let payload = [
                "ts=\(timestamp)",
                "changeCount=\(pasteboard.changeCount)",
                "types=\(types.joined(separator: ","))"
            ].joined(separator: "\n")
            data = payload.data(using: .utf8) ?? Data()
        }

        return ClipboardItem(
            pasteboardType: .deckUnsupported,
            data: data,
            previewData: nil,
            timestamp: timestamp,
            appPath: appPath,
            appName: appName,
            searchText: searchText,
            contentLength: contentLength,
            tagId: -1
        )
    }

    func makeUnsupportedItem(
        snapshot: ClipboardItem.PasteboardSnapshot,
        fallbackTypes: [String]
    ) -> ClipboardItem {
        let message = NSLocalizedString("Deck 无法解析本剪贴板内容", comment: "Clipboard: unsupported content")

        let data: Data
        var searchText = message
        var contentLength = message.count
        if let payload = encodeUnsupportedPasteboardPayload(snapshot) {
            data = payload
            if isFigmaUnsupportedPayload(payload) {
                searchText = ""
                contentLength = 0
            }
        } else {
            let rawTypes = snapshot.items.flatMap(\.types)
            let types = Array(Set(rawTypes.isEmpty ? fallbackTypes : rawTypes)).sorted()
            let payload = [
                "ts=\(snapshot.timestamp)",
                "changeCount=\(snapshot.changeCount)",
                "types=\(types.joined(separator: ","))"
            ].joined(separator: "\n")
            data = payload.data(using: .utf8) ?? Data()
        }

        return ClipboardItem(
            pasteboardType: .deckUnsupported,
            data: data,
            previewData: nil,
            timestamp: snapshot.timestamp,
            appPath: snapshot.appPath,
            appName: snapshot.appName,
            searchText: searchText,
            contentLength: contentLength,
            tagId: -1
        )
    }

    private func isFigmaUnsupportedPayload(_ data: Data) -> Bool {
        guard let payload = UnsupportedPasteboardPayload.decode(from: data) else { return false }
        for item in payload.items {
            guard let html = item.htmlString(), !html.isEmpty else { continue }
            if html.contains("(figma)") {
                return true
            }
        }
        return false
    }
}
