// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import UniformTypeIdentifiers

@MainActor
enum ClipboardLinkCleaner {
    private static let urlName = NSPasteboard.PasteboardType("public.url-name")
    private static let sourceTypes: Set<NSPasteboard.PasteboardType> = [
        .init("org.nspasteboard.source"),
        .init("org.chromium.source-url"),
        .init("org.chromium.internal.source-rfh-token"),
    ]
    private enum LegacyURLType: String {
        case appleURL = "Apple URL pasteboard type"
        case urlsWithTitles = "WebURLsWithTitlesPboardType"

        init?(pasteboardType: NSPasteboard.PasteboardType) {
            let identifier = pasteboardType.rawValue
            let tag = UTTagClass(rawValue: "com.apple.nspboard-type")
            self.init(rawValue: UTType(identifier)?.tags[tag]?.first ?? identifier)
        }

        func cleanedValue(from data: Data, original: String, cleaned: String) -> Any? {
            guard let value = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return nil }
            switch self {
            case .appleURL:
                guard var fields = value as? [String], fields.count == 2, fields[0] == original else { return nil }
                fields[0] = cleaned
                if fields[1] == original { fields[1] = cleaned }
                return fields
            case .urlsWithTitles:
                guard let fields = value as? [[String]], fields.count == 2,
                      fields[0] == [original], let title = fields[1].first, fields[1].count == 1 else { return nil }
                return [[cleaned], [title == original ? cleaned : title]]
            }
        }
    }

    /// Returns the generation Deck owns after successfully writing the cleaned link.
    static func cleanedChangeCount(_ pasteboard: NSPasteboard, changeCount: Int) -> Int? {
        guard pasteboard.changeCount == changeCount,
              let items = pasteboard.pasteboardItems, items.count == 1, let item = items.first else {
            return nil
        }

        let types = item.types
        let url = types.contains(.URL) ? item.string(forType: .URL) : nil
        let rawText = types.contains(.string) ? item.string(forType: .string) : nil
        guard !types.contains(.URL) || url != nil,
              !types.contains(.string) || rawText != nil,
              let candidate = url ?? rawText else { return nil }
        // Reject non-URL clipboard text before materializing native UTF-8 storage for large strings.
        guard hasHTTPURLPrefix(candidate) else { return nil }
        let text = rawText?.inNativeStorage
        let trimmed = (url ?? text ?? candidate).trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = trimmed.prefix(8).lowercased()
        guard prefix.hasPrefix("http://") || prefix.hasPrefix("https://") else { return nil }

        let result = SmartTextService.shared.cleanTrackingParams(from: trimmed)
        guard result.didClean else { return nil }
        let title = types.contains(urlName) ? item.string(forType: urlName) : nil
        let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let text, trimmedText != result.original {
            // A URL and its display title may legitimately differ.
            guard text == title, URLComponents(string: text)?.scheme == nil else { return nil }
        }

        let backup = NSPasteboardItem()
        let replacement = NSPasteboardItem()
        var remainingBytes = 512 * 1024
        for type in types {
            // Rich selections and unknown representations may contain other content.
            let legacy = LegacyURLType(pasteboardType: type)
            guard type == .URL || type == .string || type == urlName || sourceTypes.contains(type) || legacy != nil,
                  let data = item.data(forType: type), data.count <= remainingBytes,
                  backup.setData(data, forType: type) else { return nil }
            remainingBytes -= data.count
            if let legacy {
                guard let value = legacy.cleanedValue(from: data, original: result.original, cleaned: result.cleaned),
                      replacement.setPropertyList(value, forType: type) else { return nil }
            } else if type == .URL || (type == .string && trimmedText == result.original)
                        || (type == urlName && title == result.original) {
                guard replacement.setString(result.cleaned, forType: type) else { return nil }
            } else {
                guard replacement.setData(data, forType: type) else { return nil }
            }
        }

        guard pasteboard.changeCount == changeCount else { return nil }
        let writeCount = pasteboard.clearContents()
        guard pasteboard.changeCount == writeCount else { return nil }
        if pasteboard.writeObjects([replacement]) {
            return pasteboard.changeCount == writeCount ? writeCount : nil
        }
        if pasteboard.changeCount == writeCount {
            _ = pasteboard.writeObjects([backup])
        }
        return nil
    }

    /// Checks whether `string` starts with `http://` or `https://` after leading whitespace without copying a long string.
    private static func hasHTTPURLPrefix(_ string: String) -> Bool {
        let ns = string as NSString
        let firstNonWhitespace = ns.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted)
        guard firstNonWhitespace.location != NSNotFound else { return false }
        let remaining = ns.length - firstNonWhitespace.location
        guard remaining >= 7 else { return false }
        let prefix = ns.substring(with: NSRange(location: firstNonWhitespace.location, length: min(8, remaining))).lowercased()
        return prefix.hasPrefix("http://") || prefix.hasPrefix("https://")
    }
}
