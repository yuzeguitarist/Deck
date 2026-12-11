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

    @inline(__always)
    private static func upperHexASCII(_ nibble: Int) -> UInt8 {
        UInt8(nibble + (nibble < 10 ? 48 : 55))
    }

    /// `#RRGGBB` for bytes 0...255. Same text as `String(format: "#%02X%02X%02X")`.
    private static func rgbHexByteString(_ r: Int, _ g: Int, _ b: Int) -> String? {
        guard (r | g | b) >= 0, (r | g | b) <= 255 else { return nil }
        return String(unsafeUninitializedCapacity: 7) { buf in
            buf[0] = 0x23 // '#'
            buf[1] = upperHexASCII((r >> 4) & 0xF)
            buf[2] = upperHexASCII(r & 0xF)
            buf[3] = upperHexASCII((g >> 4) & 0xF)
            buf[4] = upperHexASCII(g & 0xF)
            buf[5] = upperHexASCII((b >> 4) & 0xF)
            buf[6] = upperHexASCII(b & 0xF)
            return 7
        }
    }
}

extension String {
    @inline(__always)
    private nonisolated static func isHexDigitByte(_ byte: UInt8) -> Bool {
        (byte &- 0x30) <= 9 || ((byte | 0x20) &- 0x61) <= 5
    }

    @inline(__always)
    private nonisolated static func hexNibbleValue(_ byte: UInt8) -> UInt64? {
        let d = byte &- 0x30
        if d <= 9 { return UInt64(d) }
        let a = (byte | 0x20) &- 0x61
        if a <= 5 { return UInt64(a &+ 10) }
        return nil
    }

    nonisolated var isHexColor: Bool {
        // Same matches as `^#([A-Fa-f0-9]{6}|[A-Fa-f0-9]{8}|[A-Fa-f0-9]{3})$`.
        let check: (UnsafeBufferPointer<UInt8>) -> Bool = { raw in
            let count = raw.count
            guard count == 7 || count == 4 || count == 9 else { return false }
            guard raw[0] == 0x23 else { return false }
            for index in 1..<count {
                if !Self.isHexDigitByte(raw[index]) { return false }
            }
            return true
        }
        if let result = utf8.withContiguousStorageIfAvailable(check) {
            return result
        }
        var copy = self
        return copy.withUTF8(check)
    }

    var hexColor: NSColor? {
        let parse: (UnsafeBufferPointer<UInt8>) -> (rgb: UInt64, digits: Int)? = { raw in
            let count = raw.count
            guard count == 7 || count == 4 || count == 9, raw[0] == 0x23 else { return nil }
            var acc: UInt64 = 0
            for index in 1..<count {
                guard let digit = Self.hexNibbleValue(raw[index]) else { return nil }
                acc = (acc << 4) | digit
            }
            return (acc, count - 1)
        }
        let parsed: (rgb: UInt64, digits: Int)?
        if let fast = utf8.withContiguousStorageIfAvailable(parse) {
            parsed = fast
        } else {
            var copy = self
            parsed = copy.withUTF8(parse)
        }
        guard let (rgb, digits) = parsed else { return nil }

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
