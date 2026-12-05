// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CryptoKit

/// Original representations of a single pasteboard item, in its declared order.
/// A nil payload refers to the bytes already stored as the history item's primary data.
nonisolated struct ClipboardRepresentations: Codable {
    struct Entry: Codable {
        let type: String
        let data: Data?
    }

    let entries: [Entry]

    static func supports(_ type: PasteboardType) -> Bool {
        type != .fileURL && (PasteboardType.supportedTypes.contains(type) || type == .html || type == .tabularText)
    }

    init?(snapshot: ClipboardItem.PasteboardSnapshot, primaryType: PasteboardType, primaryData: Data) {
        guard snapshot.items.count == 1, let item = snapshot.firstItem,
              !item.pasteboardTypes.contains(.fileURL), Self.supports(primaryType) else { return nil }
        entries = item.pasteboardTypes.compactMap { type in
            guard Self.supports(type), let data = item.data(forType: type) else { return nil }
            return Entry(type: type.rawValue, data: type == primaryType && data == primaryData ? nil : data)
        }
        guard entries.count > 1 else { return nil }
    }

    func encode() -> Data? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(self)
    }

    static func decode(_ data: Data) -> Self? {
        guard let value = try? PropertyListDecoder().decode(Self.self, from: data),
              value.entries.count > 1,
              value.entries.filter({ $0.data == nil }).count <= 1,
              Set(value.entries.map(\.type)).count == value.entries.count,
              value.entries.allSatisfy({ supports(PasteboardType($0.type)) }) else { return nil }
        return value
    }

    static func uniqueID(primaryData: Data, archive: Data?) -> String {
        guard let archive else { return primaryData.sha256Hex }
        var digest = SHA256()
        digest.update(data: Data("Deck clipboard representations v1".utf8))
        digest.update(data: Data(SHA256.hash(data: primaryData)))
        digest.update(data: archive)
        return SHA256HexDigits.encode(digest.finalize())
    }

    @MainActor
    func write(to pasteboard: NSPasteboard, primaryType: PasteboardType,
               primaryData: () -> Data?, asPlainText: Bool, beforeWrite: () -> Void) -> Bool {
        if asPlainText {
            guard let entry = entries.first(where: { $0.type == PasteboardType.string.rawValue }),
                  let data = entry.data ?? (primaryType == .string ? primaryData() : nil) else { return false }
            beforeWrite()
            return pasteboard.setData(data, forType: .string)
        }

        let item = NSPasteboardItem()
        for entry in entries {
            let type = PasteboardType(entry.type)
            guard let data = entry.data ?? (type == primaryType ? primaryData() : nil),
                  item.setData(data, forType: type) else { return false }
        }
        beforeWrite()
        return pasteboard.writeObjects([item])
    }
}
