// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// SF Symbols enrichment (MVP): only 4 symbols are supported

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum SFSymbolService {
    /// MVP: only 4 common symbols are supported.
    private static let supportedSymbolNames: Set<String> = [
        "heart.fill", "star.fill", "checkmark.circle.fill", "xmark.circle.fill"
    ]

    /// SF Symbols PUA character mapping (characters produced by "Copy Symbol" in the SF Symbols app).
    /// MVP: some symbols may lack a PUA mapping; the UI then hides the character.
    static let symbolCharacterByName: [String: String] = [:]

    static func extractSupportedSymbolName(from string: String?) -> String? {
        guard let string = string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !string.isEmpty else { return nil }
        let lower = string.lowercased()
        if supportedSymbolNames.contains(lower) { return lower }
        if supportedSymbolNames.contains(string) { return string }
        for name in supportedSymbolNames {
            if string == name || string.contains(name) { return name }
        }
        return nil
    }

    static func extractSupportedSymbolName(from item: NSPasteboardItem) -> String? {
        let types: [NSPasteboard.PasteboardType] = [
            .string,
            NSPasteboard.PasteboardType("public.utf8-plain-text"),
            NSPasteboard.PasteboardType("public.url")
        ]
        for type in types {
            if let str = item.string(forType: type), let name = extractSupportedSymbolName(from: str) {
                return name
            }
            if let data = item.data(forType: type),
               let str = String(data: data, encoding: .utf8),
               let name = extractSupportedSymbolName(from: str) {
                return name
            }
        }
        return nil
    }

    static func copySymbolCharacter(_ symbolName: String) {
        guard supportedSymbolNames.contains(symbolName) else { return }
        let char = symbolCharacterByName[symbolName] ?? ""
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(char, forType: .string)
    }

    static func copySymbolName(_ symbolName: String) {
        guard supportedSymbolNames.contains(symbolName) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(symbolName, forType: .string)
    }

    static func copySymbolImage(_ symbolName: String) {
        guard supportedSymbolNames.contains(symbolName) else { return }
        let config = NSImage.SymbolConfiguration(pointSize: 64, weight: .regular)
        guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pngData = bitmap.representation(using: .png, properties: [:]) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(pngData, forType: .png)
    }

    static func copySymbolSVG(_ symbolName: String) {
        guard supportedSymbolNames.contains(symbolName) else { return }
        let config = NSImage.SymbolConfiguration(pointSize: 64, weight: .regular)
        guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pngData = bitmap.representation(using: .png, properties: [:]) else { return }
        let base64 = pngData.base64EncodedString()
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
        <image href="data:image/png;base64,\(base64)" width="64" height="64"/>
        </svg>
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(svg, forType: .html)
    }
}
