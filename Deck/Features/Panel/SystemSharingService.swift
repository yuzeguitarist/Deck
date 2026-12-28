// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

//  macOS system sharing service bridge for ClipboardItem.

import AppKit

enum SystemSharingService {

    /// Pre-computed list of system sharing services.
    /// Queried once with a representative file URL so the result is valid for all file-based shares.
    /// Safe to call inside SwiftUI view builders — no disk I/O involved.
    nonisolated(unsafe) private static var _cachedServices: [NSSharingService]?
    private static let cacheLock = NSLock()

    static var cachedServices: [NSSharingService] {
        cacheLock.lock()
        if let cached = _cachedServices {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let representative: [Any] = [URL(fileURLWithPath: NSTemporaryDirectory())]
        let services = legacySharingServices(for: representative)
        cacheLock.lock()
        _cachedServices = services
        cacheLock.unlock()
        return services
    }

    private static let delayedPrewarm: Void = {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) {
            _ = cachedServices
        }
    }()

    static func scheduleCachedServicesPrewarm() {
        _ = delayedPrewarm
    }

    /// Prepare shareable items and perform the sharing service.
    /// This writes temp files to disk — must only be called from a user-initiated action, never
    /// from a SwiftUI view builder.
    static func performShare(for item: ClipboardItem, service: NSSharingService) {
        let items = shareableItems(for: item)
        guard !items.isEmpty else { return }
        service.perform(withItems: items)
    }

    /// The entries of a menu that shares a link.
    static func menuEntries(for link: URL) -> [SettingsMenuEntry] {
        legacySharingServices(for: [link]).map { service in
            .item(service.title, icon: .image(service.image)) { service.perform(withItems: [link]) }
        }
    }

    // MARK: - Item preparation (private, disk I/O)

    private static func shareableItems(for item: ClipboardItem) -> [Any] {
        switch item.itemType {
        case .image:
            return imageShareItems(for: item)
        case .file:
            return fileShareItems(for: item)
        case .url:
            if let url = item.url { return [url] }
            return textShareItems(for: item)
        case .color:
            return textShareItems(for: item)
        default:
            return textShareItems(for: item)
        }
    }

    private static func imageShareItems(for item: ClipboardItem) -> [Any] {
        let imageData = item.resolvedData() ?? item.data
        guard !imageData.isEmpty else { return [] }
        let ext = detectImageExtension(from: imageData)
        let filename = "image_\(item.timestamp).\(ext)"
        do {
            let url = try TemporaryFileManager.shared.writeData(imageData, filename: filename)
            return [url]
        } catch {
            return []
        }
    }

    private static func fileShareItems(for item: ClipboardItem) -> [Any] {
        let resolved = item.normalizedFilePaths
        guard !resolved.isEmpty else { return [] }
        let urls: [URL] = resolved.compactMap { path in
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return URL(fileURLWithPath: path)
        }
        return urls.isEmpty ? [] : urls
    }

    private static func textShareItems(for item: ClipboardItem) -> [Any] {
        let text = item.searchText
        guard !text.isEmpty else { return [] }
        let (baseName, ext) = SmartTextService.shared.generateSmartFilename(for: text)
        let safeName = sanitizeFilename(baseName)
        let filename = "\(safeName).\(ext)"
        do {
            let url = try TemporaryFileManager.shared.writeText(text, filename: filename)
            return [url]
        } catch {
            return [text]
        }
    }

    private static func sanitizeFilename(_ name: String) -> String {
        let cleaned = name
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t"))
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "text" : String(cleaned.prefix(50))
    }

    private static func legacySharingServices(for items: [Any]) -> [NSSharingService] {
        let selector = NSSelectorFromString("sharingServicesForItems:")
        guard let method = class_getClassMethod(NSSharingService.self, selector) else {
            return []
        }
        typealias Function = @convention(c) (AnyClass, Selector, NSArray) -> NSArray
        let implementation = method_getImplementation(method)
        let function = unsafeBitCast(implementation, to: Function.self)
        let result = function(NSSharingService.self, selector, items as NSArray)
        return result as? [NSSharingService] ?? []
    }

    private static func detectImageExtension(from data: Data) -> String {
        guard data.count >= 12 else { return "png" }
        return data.withUnsafeBytes { raw -> String in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard bytes.count >= 12 else { return "png" }
            if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF { return "jpg" }
            if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 { return "png" }
            if bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 { return "gif" }
            if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46,
               bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 { return "webp" }
            if (bytes[0] == 0x49 && bytes[1] == 0x49) || (bytes[0] == 0x4D && bytes[1] == 0x4D) { return "tiff" }
            return "png"
        }
    }
}
