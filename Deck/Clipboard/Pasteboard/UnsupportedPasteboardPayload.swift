// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

struct UnsupportedPasteboardPayload: Codable {
    let version: Int
    let timestamp: Int64
    let changeCount: Int
    let items: [UnsupportedPasteboardItem]

    static func decode(from data: Data) -> UnsupportedPasteboardPayload? {
        let decoder = PropertyListDecoder()
        guard let payload = try? decoder.decode(UnsupportedPasteboardPayload.self, from: data) else { return nil }
        guard payload.version == 1 else { return nil }
        return payload
    }
}

struct UnsupportedPasteboardItem: Codable {
    let types: [String]
    let dataByType: [String: Data]
    let stringByType: [String: String]

    func data(for type: NSPasteboard.PasteboardType) -> Data? {
        dataByType[type.rawValue]
    }

    func string(for type: NSPasteboard.PasteboardType) -> String? {
        stringByType[type.rawValue]
    }

    func htmlString() -> String? {
        if let html = string(for: .html) { return html }
        if let data = data(for: .html) {
            if let text = String(data: data, encoding: .utf8) { return text }
            if let text = String(data: data, encoding: .utf16) { return text }
            if let text = String(data: data, encoding: .utf16LittleEndian) { return text }
            if let text = String(data: data, encoding: .utf16BigEndian) { return text }
            // Fallback: lossy UTF-8 to tolerate invalid sequences in HTML payloads.
            let lossy = String(decoding: data, as: UTF8.self)
            if !lossy.isEmpty { return lossy }
        }
        return nil
    }
}
