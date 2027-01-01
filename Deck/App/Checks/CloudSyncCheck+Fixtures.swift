// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension CloudSyncCheck {
    nonisolated static func id(_ text: String) -> String { Data(text.utf8).sha256Hex }

    func clip(
        _ text: String, age: Int64, title: String? = nil, type: PasteboardType = .string, itemType: ClipItemType = .text, tagId: Int = -1,
        isTemporary: Bool = false
    ) -> ClipboardItem {
        ClipboardItem(
            pasteboardType: type, data: Data(text.utf8), previewData: nil, timestamp: now - age, appPath: "/System/Applications/Notes.app",
            appName: "Notes", customTitle: title, searchText: text, contentLength: (text as NSString).length, tagId: tagId,
            isTemporary: isTemporary, itemType: itemType)
    }

    @discardableResult
    func save(
        _ text: String, age: Int64, title: String? = nil, type: PasteboardType = .string, itemType: ClipItemType = .text, tagId: Int = -1,
        isTemporary: Bool = false
    ) async throws -> String {
        let item = clip(text, age: age, title: title, type: type, itemType: itemType, tagId: tagId, isTemporary: isTemporary)
        guard await database.insert(item: item) > 0 else { throw Failure(description: "a clip was not stored") }
        return item.uniqueId
    }

    func save(picture: Data, age: Int64) async throws -> String {
        let item = ClipboardItem(
            pasteboardType: .png, data: picture, previewData: nil, timestamp: now - age, appPath: "", appName: "", searchText: "",
            contentLength: picture.count, itemType: .image)
        guard await database.insert(item: item) > 0 else { throw Failure(description: "a picture was not stored") }
        return item.uniqueId
    }

    /// Noise, which does not compress well.
    static func png(side: Int) -> Data {
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        var value = UInt32(side)
        for index in bytes.indices where index % 4 != 3 {
            value = value &* 1_664_525 &+ 1_013_904_223
            bytes[index] = UInt8(truncatingIfNeeded: value >> 24)
        }
        let image = CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    }
}
#endif
