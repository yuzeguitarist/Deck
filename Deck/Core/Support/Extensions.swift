// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import CryptoKit

nonisolated struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

extension Data {
    nonisolated var sha256Hex: String {
        SHA256HexDigits.encode(SHA256.hash(data: self))
    }
}

nonisolated enum SHA256HexDigits {
    private static let digits = Array("0123456789abcdef".utf8)

    static func encode(_ digest: SHA256.Digest) -> String {
        var bytes = [UInt8](repeating: 0, count: SHA256.byteCount * 2)
        for (index, byte) in digest.enumerated() {
            bytes[index * 2] = digits[Int(byte >> 4)]
            bytes[index * 2 + 1] = digits[Int(byte & 0x0F)]
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - String Extensions

extension String {
    nonisolated func asCompleteURL() -> URL? {
        var candidate = self.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return nil }

        // At least two characters, without counting a possibly huge text.
        if candidate.index(after: candidate.startIndex) != candidate.endIndex,
           let first = candidate.first,
           let last = candidate.last {
            let pairs: [(Character, Character)] = [("<", ">"), ("(", ")"), ("[", "]"), ("{", "}"), ("\"", "\""), ("'", "'")]
            if pairs.contains(where: { $0.0 == first && $0.1 == last }) {
                candidate.removeFirst()
                candidate.removeLast()
                candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Trailing punctuation never includes whitespace and is removed only from the
        // end, so any whitespace here would survive it. Checking first skips scanning
        // long texts for brackets.
        guard candidate.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        candidate = trimTrailingURLPunctuation(candidate)
        guard !candidate.isEmpty else { return nil }

        let lower = candidate.lowercased()
        guard !lower.hasPrefix("mailto:") else { return nil }

        func buildURL(_ string: String) -> URL? {
            if let url = URL(string: string) { return url }
            if let encoded = string.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
                return URL(string: encoded)
            }
            return nil
        }

        func isIPv4(_ host: String) -> Bool {
            let parts = host.split(separator: ".")
            guard parts.count == 4 else { return false }
            for part in parts {
                guard let value = Int(part), (0...255).contains(value) else { return false }
            }
            return true
        }

        func isValidHost(_ host: String) -> Bool {
            if host == "localhost" { return true }
            if isIPv4(host) { return true }
            if host.contains(":") { return true } // IPv6 literal

            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.")
            if host.rangeOfCharacter(from: allowed.inverted) != nil { return false }
            if host.contains("..") { return false }

            let labels = host.split(separator: ".")
            guard labels.count >= 2 else { return false }
            for label in labels {
                if label.isEmpty { return false }
                if label.count > 63 { return false }
                if label.hasPrefix("-") || label.hasSuffix("-") { return false }
            }
            return true
        }

        // Already has a scheme: accept common web schemes + Apple Music/Podcasts deep links.
        // Be conservative for host-less forms like `http:foo` / `music:abc` to avoid treating plain text as URL.
        if let url = buildURL(candidate),
           let scheme = url.scheme?.lowercased() {
            switch scheme {
            case "http", "https", "ftp":
                // Require a valid host for web URLs.
                guard let host = url.host, isValidHost(host) else { return nil }
                return url
            case "itms", "itmss", "music", "podcast", "podcasts":
                // Require an authority marker (://) for deep links to avoid false positives like `podcast:true`.
                guard candidate.contains("://") else { return nil }
                if let host = url.host {
                    guard isValidHost(host) else { return nil }
                }
                return url
            default:
                break
            }
        }

        if lower.hasPrefix("www.") {
            let normalized = "https://" + candidate
            if let url = buildURL(normalized), let host = url.host, isValidHost(host) {
                return url
            }
        }

        let hostPart = candidate.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true).first ?? Substring(candidate)
        let host = String(hostPart.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true).first ?? hostPart)
        if host == "localhost" || isIPv4(host) {
            let normalized = "http://" + candidate
            if let url = buildURL(normalized), let urlHost = url.host, isValidHost(urlHost) {
                return url
            }
        }

        // Bare domain validation (avoid matching "Foo.swift" as URL).
        guard !candidate.contains("@") else { return nil }
        let domainMatched: Bool
        if let bareDomainRegex = Self.bareDomainRegex {
            domainMatched = bareDomainRegex.firstMatch(
                in: candidate,
                range: NSRange(candidate.startIndex..., in: candidate)
            ) != nil
        } else {
            let domainPattern = #"^(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?:[A-Za-z]{2,63})(?::\d{2,5})?(?:/[^\s]*)?$"#
            domainMatched = candidate.range(of: domainPattern, options: .regularExpression) != nil
        }
        if domainMatched {
            let hostPart = candidate.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true).first ?? Substring(candidate)
            let hostOnly = String(hostPart.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true).first ?? hostPart)
            if let tld = hostOnly.split(separator: ".").last {
                let tldLower = tld.lowercased()
                if !Self.blockedBareDomainTLDs.contains(tldLower) {
                    let hasPathOrPort = candidate.contains("/") || candidate.contains(":")
                    if hasPathOrPort || Self.commonBareDomainTLDs.contains(tldLower) {
                        let normalized = "https://" + candidate
                        if let url = buildURL(normalized), let urlHost = url.host, isValidHost(urlHost) {
                            return url
                        }
                    }
                }
            }
        }

        return nil
    }

    private nonisolated static let urlTrailingPunctuation: Set<Character> = [
        ".", ",", ";", ":", "!", "?", "'", "\"",
        "，", "。", "；", "：", "！", "？", "、", "…"
    ]

    private nonisolated static let urlTrailingBracketPairs: [Character: Character] = [
        ")": "(", "]": "[", "}": "{", ">": "<",
        "）": "（", "】": "【", "》": "《"
    ]

    private nonisolated static let bareDomainRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?:[A-Za-z]{2,63})(?::\d{2,5})?(?:/[^\s]*)?$"#
    )

    private nonisolated static let blockedBareDomainTLDs: Set<String> = [
        // Common file / code extensions to reduce false positives for bare-domain detection.
        "swift", "js", "ts", "py", "json", "yaml", "yml", "md", "txt", "csv", "log", "plist",
        "c", "h", "m", "mm", "cpp", "hpp", "java", "kt", "cs", "rs", "go", "rb", "php",
        "html", "css", "sql", "sh", "bat",
        // Common asset / archive extensions.
        "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg", "icns", "ico",
        "pdf", "zip", "tar", "gz", "bz2", "7z", "dmg", "pkg", "app"
    ]

    private nonisolated static let commonBareDomainTLDs: Set<String> = [
        "com", "net", "org", "edu", "gov", "mil",
        "io", "ai", "app", "dev", "co", "me", "info", "biz", "name", "pro",
        "cn", "jp", "kr", "uk", "de", "fr", "es", "it", "nl", "ru", "br", "in", "au", "ca", "us",
        "ch", "se", "no", "fi", "dk", "pl", "tr", "mx", "id", "sg", "hk", "tw", "vn", "th", "my", "ph", "za", "nz",
        "tech", "site", "online", "store", "blog", "cloud"
    ]

    nonisolated private func trimTrailingURLPunctuation(_ input: String) -> String {
        var output = input
        while let last = output.last {
            if Self.urlTrailingPunctuation.contains(last) {
                output.removeLast()
                continue
            }
            if let opener = Self.urlTrailingBracketPairs[last] {
                let opens = output.filter { $0 == opener }.count
                let closes = output.filter { $0 == last }.count
                if closes > opens {
                    output.removeLast()
                    continue
                }
            }
            break
        }
        return output
    }
    
    nonisolated var isHexColor: Bool {
        // Same matches as `^#([A-Fa-f0-9]{6}|[A-Fa-f0-9]{8}|[A-Fa-f0-9]{3})$`.
        var copy = self
        var matched = false
        copy.withUTF8 { raw in
            guard raw.count == 4 || raw.count == 7 || raw.count == 9 else { return }
            guard raw[0] == 0x23 else { return }
            for index in 1..<raw.count {
                let byte = raw[index]
                let isDigit = byte >= 0x30 && byte <= 0x39
                let isUpper = byte >= 0x41 && byte <= 0x46
                let isLower = byte >= 0x61 && byte <= 0x66
                if !(isDigit || isUpper || isLower) { return }
            }
            matched = true
        }
        return matched
    }
    
    var hexColor: NSColor? {
        var copy = self
        var rgb: UInt64 = 0
        var digits = 0
        var ok = false
        copy.withUTF8 { raw in
            guard raw.count == 4 || raw.count == 7 || raw.count == 9, raw[0] == 0x23 else { return }
            var acc: UInt64 = 0
            for index in 1..<raw.count {
                let byte = raw[index]
                let digit: UInt64
                if byte >= 0x30 && byte <= 0x39 { digit = UInt64(byte - 0x30) }
                else if byte >= 0x41 && byte <= 0x46 { digit = UInt64(byte - 0x41 + 10) }
                else if byte >= 0x61 && byte <= 0x66 { digit = UInt64(byte - 0x61 + 10) }
                else { return }
                acc = (acc << 4) | digit
            }
            rgb = acc
            digits = raw.count - 1
            ok = true
        }
        guard ok else { return nil }

        switch digits {
        case 3:
            let r = CGFloat((rgb >> 8) & 0xF) / 15.0
            let g = CGFloat((rgb >> 4) & 0xF) / 15.0
            let b = CGFloat(rgb & 0xF) / 15.0
            return NSColor(red: r, green: g, blue: b, alpha: 1.0)
        case 6:
            let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
            let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
            let b = CGFloat(rgb & 0xFF) / 255.0
            return NSColor(red: r, green: g, blue: b, alpha: 1.0)
        case 8:
            let r = CGFloat((rgb >> 24) & 0xFF) / 255.0
            let g = CGFloat((rgb >> 16) & 0xFF) / 255.0
            let b = CGFloat((rgb >> 8) & 0xFF) / 255.0
            let a = CGFloat(rgb & 0xFF) / 255.0
            return NSColor(red: r, green: g, blue: b, alpha: a)
        default:
            return nil
        }
    }
    
    private nonisolated static let codeSnippetPatterns: [String] = [
        "^\\s*(func|class|struct|enum|protocol|extension|import|var|let|if|else|for|while|switch|case|return|guard|defer|do|try|catch|throw|async|await)\\s",
        "^\\s*(def|class|import|from|if|elif|else|for|while|try|except|return|yield|async|await|lambda)\\s",
        "^\\s*(function|const|let|var|if|else|for|while|switch|case|return|async|await|import|export|class)\\s",
        "^\\s*\\{[\\s\\S]*\\}\\s*$",
        "^\\s*\\[[\\s\\S]*\\]\\s*$",
        "=>|->|::|&&|\\|\\|",
        "^\\s*[#@]\\w+",
        "\\w+\\(.*\\)\\s*[{;]?$"
    ]

    private nonisolated static let codeSnippetRegexes: [NSRegularExpression] = codeSnippetPatterns.compactMap {
        try? NSRegularExpression(pattern: $0)
    }

    nonisolated var isCodeSnippet: Bool {
        guard !isEmpty else { return false }
        let range = NSRange(startIndex..., in: self)
        for regex in Self.codeSnippetRegexes {
            if regex.firstMatch(in: self, options: [], range: range) != nil {
                return true
            }
        }
        return false
    }
}

// MARK: - NSColor Extensions

extension NSColor {
    convenience init(hex: String) {
        var hexString = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if hexString.hasPrefix("#") { hexString.removeFirst() }
        
        var rgb: UInt64 = 0
        Scanner(string: hexString).scanHexInt64(&rgb)
        
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        
        self.init(red: r, green: g, blue: b, alpha: 1.0)
    }
    
    var hexString: String {
        guard let color = usingColorSpace(.sRGB) else { return "#000000" }
        let r = Int(color.redComponent * 255)
        let g = Int(color.greenComponent * 255)
        let b = Int(color.blueComponent * 255)
        if let encoded = Self.rgbHexByteString(r, g, b) {
            return encoded
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static let hexUpperDigits = Array("0123456789ABCDEF")

    /// `#RRGGBB` for bytes 0...255. Same text as `String(format: "#%02X%02X%02X")`.
    private static func rgbHexByteString(_ r: Int, _ g: Int, _ b: Int) -> String? {
        guard (0...255).contains(r), (0...255).contains(g), (0...255).contains(b) else { return nil }
        let digits = hexUpperDigits
        var chars = [Character](repeating: "#", count: 7)
        chars[1] = digits[(r >> 4) & 0xF]
        chars[2] = digits[r & 0xF]
        chars[3] = digits[(g >> 4) & 0xF]
        chars[4] = digits[g & 0xF]
        chars[5] = digits[(b >> 4) & 0xF]
        chars[6] = digits[b & 0xF]
        return String(chars)
    }
}

extension Int64 {
    func formattedDate() -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(self))
        return DeckFormatters.shortDateTime().string(from: date)
    }
    
    func relativeDate() -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(self))
        return DeckFormatters.relativeDate().localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - NSImage Extensions

extension NSImage {
    func resized(to size: CGSize) -> NSImage {
        let newImage = NSImage(size: size)
        newImage.lockFocus()
        self.draw(in: NSRect(origin: .zero, size: size),
                  from: NSRect(origin: .zero, size: self.size),
                  operation: .copy,
                  fraction: 1.0)
        newImage.unlockFocus()
        return newImage
    }
    
    func resizedSafely(maxSize: CGFloat) -> NSImage? {
        let originalSize = self.size
        guard originalSize.width > 0, originalSize.height > 0 else { return nil }
        
        let scale = min(maxSize / originalSize.width, maxSize / originalSize.height, 1.0)
        let newSize = CGSize(width: originalSize.width * scale, height: originalSize.height * scale)
        
        return autoreleasepool {
            let newImage = NSImage(size: newSize)
            newImage.lockFocus()
            NSGraphicsContext.current?.imageInterpolation = .high
            self.draw(in: NSRect(origin: .zero, size: newSize),
                      from: NSRect(origin: .zero, size: originalSize),
                      operation: .copy,
                      fraction: 1.0)
            newImage.unlockFocus()
            return newImage
        }
    }
    
    var dominantColor: NSColor {
        guard let tiffData = self.tiffRepresentation,
              let _ = NSBitmapImageRep(data: tiffData) else {
            return .gray
        }
        
        let resized = self.resized(to: CGSize(width: 20, height: 20))
        guard let resizedTiff = resized.tiffRepresentation,
              let resizedBitmap = NSBitmapImageRep(data: resizedTiff) else {
            return .gray
        }
        
        var colorCounts: [UInt32: Int] = [:]
        
        for y in 0..<Int(resizedBitmap.pixelsHigh) {
            for x in 0..<Int(resizedBitmap.pixelsWide) {
                guard let color = resizedBitmap.colorAt(x: x, y: y) else { continue }
                let rgb = color.usingColorSpace(.sRGB)
                guard let c = rgb else { continue }
                
                let r = UInt32(c.redComponent * 255) / 32 * 32
                let g = UInt32(c.greenComponent * 255) / 32 * 32
                let b = UInt32(c.blueComponent * 255) / 32 * 32
                let key = (r << 16) | (g << 8) | b
                
                colorCounts[key, default: 0] += 1
            }
        }
        
        guard let mostCommon = colorCounts.max(by: { $0.value < $1.value }) else {
            return .gray
        }
        
        let r = CGFloat((mostCommon.key >> 16) & 0xFF) / 255.0
        let g = CGFloat((mostCommon.key >> 8) & 0xFF) / 255.0
        let b = CGFloat(mostCommon.key & 0xFF) / 255.0
        
        return NSColor(red: r, green: g, blue: b, alpha: 1.0)
    }
}

extension View {
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }
}

extension Character {
    /// True for CJK Unified Ideographs.
    nonisolated var isChineseCharacter: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        // CJK Unified Ideographs: U+4E00 - U+9FFF
        // CJK Unified Ideographs Extension A: U+3400 - U+4DBF
        return (0x4E00...0x9FFF).contains(scalar.value) ||
               (0x3400...0x4DBF).contains(scalar.value)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        guard index >= 0 && index < count else { return nil }
        return self[index]
    }
}

extension Notification.Name {
    static let clipboardPauseStateChanged = Notification.Name("clipboardPauseStateChanged")
    static let databaseError = Notification.Name("databaseError")
}

// MARK: - NSAttributedString Extensions

extension NSAttributedString {
    nonisolated convenience init?(with data: Data?, type: NSPasteboard.PasteboardType) {
        guard let data = data else { return nil }

        do {
            switch type {
            case .rtf:
                let value = try NSAttributedString(
                    data: data,
                    options: [.documentType: NSAttributedString.DocumentType.rtf],
                    documentAttributes: nil
                )
                self.init(attributedString: value)
            case .rtfd, .flatRTFD:
                let value = try NSAttributedString(
                    data: data,
                    options: [.documentType: NSAttributedString.DocumentType.rtfd],
                    documentAttributes: nil
                )
                self.init(attributedString: value)
            case .string:
                guard let str = String(data: data, encoding: .utf8) else {
                    return nil
                }
                self.init(string: str)
            default:
                return nil
            }
        } catch {
            return nil
        }
    }
    
    nonisolated func toData(with type: NSPasteboard.PasteboardType) -> Data? {
        switch type {
        case .rtf:
            return try? data(from: NSRange(location: 0, length: length),
                            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        case .rtfd, .flatRTFD:
            return try? data(from: NSRange(location: 0, length: length),
                            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
        default:
            return string.data(using: .utf8)
        }
    }
}
