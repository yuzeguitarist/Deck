// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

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

extension String {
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
}
