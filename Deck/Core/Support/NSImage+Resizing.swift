// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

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
