// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CoreText

extension CardTextSurfacePool {
    // MARK: - Active Render Context & Caches

    static var activeContext: CGContext?
    static var activeAppearance: NSAppearance?

    private struct AttrKey: Hashable {
        let fontID: ObjectIdentifier
        let colorHash: Int
    }

    private struct CTLineCacheKey: Hashable {
        let fontID: ObjectIdentifier
        let colorHash: Int
        let maxWidthBucket: Int
        let text: String
    }

    private struct CachedCTLine {
        let line: CTLine
        let width: CGFloat
        let ascent: CGFloat
    }

    private struct ASCIIFontTable {
        let ctFont: CTFont
        let glyphs: [CGGlyph]      // 95 entries for 0x20...0x7E
        let advances: [CGFloat]    // 95 entries matching glyphs
        let ascent: CGFloat
        let lineHeight: CGFloat
        let ellipsisGlyph: CGGlyph
        let ellipsisAdvance: CGFloat
        let isValid: Bool
    }

    private static let fallbackFont11 = NSFont.systemFont(ofSize: 11, weight: .regular)
    private static let fallbackFont12 = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static var attrCache: [AttrKey: CFDictionary] = [:]
    private static var ellipsisCache: [AttrKey: CTLine] = [:]
    private static var ctLineCache: [CTLineCacheKey: CachedCTLine] = [:]
    private static var asciiTables: [ObjectIdentifier: ASCIIFontTable] = [:]

    private static let wrappedLeftStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        p.alignment = .left
        return p
    }()

    private static let wrappedCenterStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        p.alignment = .center
        return p
    }()

    static func clearDrawingCaches() {
        attrCache.removeAll(keepingCapacity: false)
        ellipsisCache.removeAll(keepingCapacity: false)
        ctLineCache.removeAll(keepingCapacity: false)
        asciiTables.removeAll(keepingCapacity: false)
    }

    private static func cachedAttributes(font: NSFont, cgColor: CGColor) -> CFDictionary {
        let key = AttrKey(fontID: ObjectIdentifier(font), colorHash: cgColor.hashValue)
        if let hit = attrCache[key] { return hit }
        let dict = [kCTFontAttributeName: font as CTFont, kCTForegroundColorAttributeName: cgColor] as CFDictionary
        if attrCache.count >= 64 { attrCache.removeAll(keepingCapacity: true) }
        attrCache[key] = dict
        return dict
    }

    private static func ellipsisToken(font: NSFont, cgColor: CGColor) -> CTLine {
        let key = AttrKey(fontID: ObjectIdentifier(font), colorHash: cgColor.hashValue)
        if let cached = ellipsisCache[key] { return cached }
        let attrs = cachedAttributes(font: font, cgColor: cgColor)
        let cfAttr = CFAttributedStringCreate(kCFAllocatorDefault, "…" as CFString, attrs)!
        let token = CTLineCreateWithAttributedString(cfAttr)
        if ellipsisCache.count >= 64 { ellipsisCache.removeAll(keepingCapacity: true) }
        ellipsisCache[key] = token
        return token
    }

    private static func asciiTable(for font: NSFont) -> ASCIIFontTable {
        let key = ObjectIdentifier(font)
        if let hit = asciiTables[key] { return hit }
        let ctFont = font as CTFont
        var chars = [UniChar](repeating: 0, count: 95)
        for i in 0..<95 { chars[i] = UniChar(0x20 + i) }
        var glyphs = [CGGlyph](repeating: 0, count: 95)
        let ok = CTFontGetGlyphsForCharacters(ctFont, chars, &glyphs, 95)
        var advancesCG = [CGSize](repeating: .zero, count: 95)
        var advances = [CGFloat](repeating: 0, count: 95)
        if ok {
            _ = CTFontGetAdvancesForGlyphs(ctFont, .horizontal, glyphs, &advancesCG, 95)
            for i in 0..<95 { advances[i] = advancesCG[i].width }
        }
        var ellChar: UniChar = 0x2026
        var ellGlyph: CGGlyph = 0
        let ellOK = CTFontGetGlyphsForCharacters(ctFont, &ellChar, &ellGlyph, 1)
        var ellAdv = CGSize.zero
        if ellOK {
            _ = CTFontGetAdvancesForGlyphs(ctFont, .horizontal, &ellGlyph, &ellAdv, 1)
        }
        let ascent = CTFontGetAscent(ctFont)
        let descent = CTFontGetDescent(ctFont)
        let leading = CTFontGetLeading(ctFont)
        let table = ASCIIFontTable(
            ctFont: ctFont,
            glyphs: glyphs,
            advances: advances,
            ascent: ascent,
            lineHeight: max(1, ceil(ascent + descent + leading)),
            ellipsisGlyph: ellGlyph,
            ellipsisAdvance: ellAdv.width,
            isValid: ok && ellOK
        )
        if asciiTables.count >= 24 { asciiTables.removeAll(keepingCapacity: true) }
        asciiTables[key] = table
        return table
    }

    // MARK: - Single-Line Fast Path (Direct ASCII CTFontDrawGlyphs + 128-Entry CTLine Cache)

    static func drawSingleLine(
        _ string: String,
        font: NSFont,
        color: NSColor,
        in rect: CGRect,
        alignment: NSTextAlignment = .left
    ) {
        guard !string.isEmpty, rect.width > 0.5, rect.height > 0.5, let ctx = activeContext else { return }
        let cgColor = color.cgColor

        // Fast path 1: pure printable ASCII via precomputed glyph+advance LUT (zero TTypesetter / ICU / CFLocale).
        let utf8 = string.utf8
        let byteCount = utf8.count
        if byteCount <= 160 {
            let table = asciiTable(for: font)
            if table.isValid, drawPureASCIISingleLine(utf8: utf8, count: byteCount, table: table, cgColor: cgColor, in: rect, alignment: alignment, ctx: ctx) {
                return
            }
        }

        // Fast path 2: 128-entry CTLine LRU cache for repeated short non-ASCII / special strings (e.g., "图片", "4096 × 2901").
        let widthBucket = Int((rect.width * 2).rounded())
        let cacheKey = byteCount <= 64
            ? CTLineCacheKey(fontID: ObjectIdentifier(font), colorHash: cgColor.hashValue, maxWidthBucket: widthBucket, text: string)
            : nil
        let resolved: CachedCTLine
        if let cacheKey, let hit = ctLineCache[cacheKey] {
            resolved = hit
        } else {
            let attrs = cachedAttributes(font: font, cgColor: cgColor)
            let cfAttr = CFAttributedStringCreate(kCFAllocatorDefault, string as CFString, attrs)!
            let rawLine = CTLineCreateWithAttributedString(cfAttr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            var lineW = CGFloat(CTLineGetTypographicBounds(rawLine, &ascent, &descent, &leading))
            let finalLine: CTLine
            if lineW > rect.width + 0.5 {
                let token = ellipsisToken(font: font, cgColor: cgColor)
                if let truncated = CTLineCreateTruncatedLine(rawLine, Double(rect.width), .end, token) {
                    finalLine = truncated
                    lineW = CGFloat(CTLineGetTypographicBounds(truncated, &ascent, &descent, &leading))
                } else {
                    finalLine = rawLine
                }
            } else {
                finalLine = rawLine
            }
            resolved = CachedCTLine(line: finalLine, width: lineW, ascent: ascent)
            if let cacheKey {
                if ctLineCache.count >= 128 { ctLineCache.removeAll(keepingCapacity: true) }
                ctLineCache[cacheKey] = resolved
            }
        }

        let drawX: CGFloat = switch alignment {
        case .right: rect.maxX - min(resolved.width, rect.width)
        case .center: rect.minX + (rect.width - min(resolved.width, rect.width)) * 0.5
        default: rect.minX
        }
        let baselineY = rect.minY + ceil(resolved.ascent)
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: drawX, y: baselineY)
        CTLineDraw(resolved.line, ctx)
        ctx.restoreGState()
    }

    private static func drawPureASCIISingleLine(
        utf8: String.UTF8View,
        count: Int,
        table: ASCIIFontTable,
        cgColor: CGColor,
        in rect: CGRect,
        alignment: NSTextAlignment,
        ctx: CGContext
    ) -> Bool {
        let cap = count + 1
        return withUnsafeTemporaryAllocation(of: CGGlyph.self, capacity: cap) { glyphs in
            withUnsafeTemporaryAllocation(of: CGPoint.self, capacity: cap) { positions in
                var drawCount = 0
                var totalW: CGFloat = 0
                var truncated = false
                let maxW = rect.width
                let ellW = table.ellipsisAdvance
                let glyphLUT = table.glyphs
                let advLUT = table.advances

                for byte in utf8 {
                    if byte < 0x20 || byte > 0x7E {
                        return false
                    }
                    let idx = Int(byte - 0x20)
                    let adv = advLUT[idx]
                    if totalW + adv > maxW + 0.5 {
                        truncated = true
                        break
                    }
                    glyphs[drawCount] = glyphLUT[idx]
                    positions[drawCount] = CGPoint(x: totalW, y: 0)
                    drawCount += 1
                    totalW += adv
                }

                if truncated {
                    while drawCount > 0 && (totalW + ellW > maxW + 0.5) {
                        drawCount -= 1
                        totalW = positions[drawCount].x
                    }
                    glyphs[drawCount] = table.ellipsisGlyph
                    positions[drawCount] = CGPoint(x: totalW, y: 0)
                    drawCount += 1
                    totalW += ellW
                }

                guard drawCount > 0 else { return true }

                let drawX: CGFloat = switch alignment {
                case .right: rect.maxX - min(totalW, maxW)
                case .center: rect.minX + (maxW - min(totalW, maxW)) * 0.5
                default: rect.minX
                }
                let baselineY = rect.minY + ceil(table.ascent)

                ctx.saveGState()
                ctx.clip(to: rect)
                ctx.setFillColor(cgColor)
                // Encode draw origin directly in textMatrix so glyph positions remain (advX, 0) in upright text space.
                ctx.textMatrix = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: drawX, ty: baselineY)
                CTFontDrawGlyphs(table.ctFont, glyphs.baseAddress!, positions.baseAddress!, drawCount, ctx)
                ctx.restoreGState()
                return true
            }
        }
    }

    static func drawSingleLineAttributed(
        _ attributed: NSAttributedString,
        in rect: CGRect,
        alignment: NSTextAlignment = .left
    ) {
        guard attributed.length > 0, rect.width > 0.5, rect.height > 0.5, let ctx = activeContext else { return }
        let rawLine = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        var lineW = CGFloat(CTLineGetTypographicBounds(rawLine, &ascent, &descent, &leading))
        let drawLine: CTLine
        if lineW > rect.width + 0.5 {
            let firstFont = (attributed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont) ?? fallbackFont11
            let firstColor = (attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) ?? .secondaryLabelColor
            let token = ellipsisToken(font: firstFont, cgColor: firstColor.cgColor)
            if let truncated = CTLineCreateTruncatedLine(rawLine, Double(rect.width), .end, token) {
                drawLine = truncated
                lineW = CGFloat(CTLineGetTypographicBounds(truncated, &ascent, &descent, &leading))
            } else {
                drawLine = rawLine
            }
        } else {
            drawLine = rawLine
        }

        let drawX: CGFloat = switch alignment {
        case .right: rect.maxX - min(lineW, rect.width)
        case .center: rect.minX + (rect.width - min(lineW, rect.width)) * 0.5
        default: rect.minX
        }
        let baselineY = rect.minY + ceil(ascent)
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: drawX, y: baselineY)
        CTLineDraw(drawLine, ctx)
        ctx.restoreGState()
    }

    // MARK: - Direct CoreText Wrapped Multi-Line Layout (Replaces Slow NSCoreTypesetter)

    /// Zero-AppKit multi-line word-wrapped drawing for plain strings:
    /// pure-ASCII strings use a stack-allocated `CTFontDrawGlyphs` fast path (zero `CTTypesetter` / ICU);
    /// non-ASCII strings fall back to cached `CFDictionary` + `CTTypesetter`.
    static func drawWrappedPlain(
        _ string: String,
        font: NSFont,
        color: NSColor,
        in rect: CGRect,
        alignment: NSTextAlignment = .left
    ) {
        guard !string.isEmpty, rect.width > 0.5, rect.height > 0.5, let ctx = activeContext else { return }
        let cgColor = color.cgColor
        let utf8 = string.utf8
        let byteCount = utf8.count
        if byteCount <= 1_024 {
            let table = asciiTable(for: font)
            if table.isValid, drawWrappedPlainASCII(
                utf8: utf8,
                count: byteCount,
                table: table,
                cgColor: cgColor,
                in: rect,
                alignment: alignment,
                ctx: ctx
            ) {
                return
            }
        }
        let attrs = cachedAttributes(font: font, cgColor: cgColor)
        let cfAttr = CFAttributedStringCreate(kCFAllocatorDefault, string as CFString, attrs)!
        let totalLen = CFAttributedStringGetLength(cfAttr)
        guard totalLen > 0 else { return }
        drawTypesetLines(
            typesetter: CTTypesetterCreateWithAttributedString(cfAttr),
            nsString: string as NSString,
            totalLen: totalLen,
            fallbackFont: font,
            fallbackColor: cgColor,
            attributed: nil,
            in: rect,
            alignment: alignment,
            ctx: ctx
        )
    }

    private static func drawWrappedPlainASCII(
        utf8: String.UTF8View,
        count: Int,
        table: ASCIIFontTable,
        cgColor: CGColor,
        in rect: CGRect,
        alignment: NSTextAlignment,
        ctx: CGContext
    ) -> Bool {
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: count) { bytes in
            // Copy UTF-8 into a fast indexed stack buffer while verifying pure printable ASCII + LF/CR.
            var len = 0
            var prevCR = false
            for b in utf8 {
                if b == 0x0A {
                    if !prevCR {
                        bytes[len] = 0x0A
                        len += 1
                    }
                    prevCR = false
                } else if b == 0x0D {
                    bytes[len] = 0x0A
                    len += 1
                    prevCR = true
                } else if b >= 0x20 && b <= 0x7E {
                    bytes[len] = b
                    len += 1
                    prevCR = false
                } else {
                    // Non-ASCII (CJK, emoji, smart quotes) or tab -> fall back to CoreText CTTypesetter.
                    return false
                }
            }
            guard len > 0 else { return true }

            let lineCap = min(len + 1, 256)
            return withUnsafeTemporaryAllocation(of: CGGlyph.self, capacity: lineCap) { lineGlyphs in
                withUnsafeTemporaryAllocation(of: CGPoint.self, capacity: lineCap) { linePositions in
                    let glyphLUT = table.glyphs
                    let advLUT = table.advances
                    let maxW = rect.width
                    let lineH = table.lineHeight
                    let ascentCeil = ceil(table.ascent)
                    let ellW = table.ellipsisAdvance
                    var curY = rect.minY
                    var pos = 0

                    ctx.saveGState()
                    ctx.clip(to: rect)
                    ctx.setFillColor(cgColor)
                    defer { ctx.restoreGState() }

                    while pos < len && curY + lineH <= rect.maxY + 0.5 {
                        let isLastVisibleLine = (curY + lineH * 2 > rect.maxY + 0.5)
                        var drawCount = 0
                        var lineW: CGFloat = 0
                        var seenNonSpace = false
                        var lastBreakDrawCount = -1
                        var lastBreakW: CGFloat = 0
                        var lastBreakNextPos = -1
                        var nextPos = len
                        var i = pos

                        while i < len {
                            let b = bytes[i]
                            if b == 0x0A {
                                nextPos = i + 1
                                break
                            }
                            let idx = Int(b - 0x20)
                            let adv = advLUT[idx]
                            if lineW + adv > maxW + 0.5 || drawCount >= lineCap - 1 {
                                if isLastVisibleLine {
                                    while drawCount > 0 && (lineW + ellW > maxW + 0.5) {
                                        drawCount -= 1
                                        lineW = linePositions[drawCount].x
                                    }
                                    lineGlyphs[drawCount] = table.ellipsisGlyph
                                    linePositions[drawCount] = CGPoint(x: lineW, y: 0)
                                    drawCount += 1
                                    lineW += ellW
                                    nextPos = len
                                } else if lastBreakDrawCount > 0 {
                                    drawCount = lastBreakDrawCount
                                    lineW = lastBreakW
                                    nextPos = lastBreakNextPos
                                } else {
                                    nextPos = drawCount == 0 ? (i + 1) : i
                                }
                                break
                            }
                            lineGlyphs[drawCount] = glyphLUT[idx]
                            linePositions[drawCount] = CGPoint(x: lineW, y: 0)
                            drawCount += 1
                            lineW += adv
                            if b == 0x20 {
                                if seenNonSpace {
                                    lastBreakDrawCount = drawCount - 1
                                    lastBreakW = lineW - adv
                                    lastBreakNextPos = i + 1
                                }
                            } else {
                                seenNonSpace = true
                            }
                            i += 1
                        }

                        if drawCount > 0 {
                            let drawX: CGFloat = (alignment == .center)
                                ? rect.minX + (maxW - min(lineW, maxW)) * 0.5
                                : rect.minX
                            ctx.textMatrix = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: drawX, ty: curY + ascentCeil)
                            CTFontDrawGlyphs(table.ctFont, lineGlyphs.baseAddress!, linePositions.baseAddress!, drawCount, ctx)
                        }

                        curY += lineH
                        pos = nextPos
                        if isLastVisibleLine {
                            break
                        }
                    }
                    return true
                }
            }
        }
    }

    static func drawWrapped(
        _ attributed: NSAttributedString,
        in rect: CGRect,
        alignment: NSTextAlignment? = nil
    ) {
        let totalLen = attributed.length
        guard totalLen > 0, rect.width > 0.5, rect.height > 0.5, let ctx = activeContext else { return }

        // Rich Markdown/attributed text with attachments, inline backgrounds, or custom paragraph spacing
        // uses AppKit's rich text drawer for 100% pixel parity; plain/uniform attributed strings use CTTypesetter.
        var needsAppKitRichDraw = false
        let fullRange = NSRange(location: 0, length: totalLen)
        attributed.enumerateAttributes(in: fullRange, options: []) { attrs, _, stop in
            if attrs[.attachment] != nil || attrs[.backgroundColor] != nil || attrs[.paragraphStyle] != nil {
                needsAppKitRichDraw = true
                stop.pointee = true
            }
        }
        if needsAppKitRichDraw {
            guard let appearance = activeAppearance else { return }
            appearance.performAsCurrentDrawingAppearance {
                let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsCtx
                defer { NSGraphicsContext.restoreGraphicsState() }
                if let alignment {
                    let mutable = NSMutableAttributedString(attributedString: attributed)
                    let style: NSParagraphStyle = alignment == .center ? wrappedCenterStyle : wrappedLeftStyle
                    mutable.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: mutable.length))
                    mutable.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                } else {
                    attributed.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                }
            }
            return
        }

        drawTypesetLines(
            typesetter: CTTypesetterCreateWithAttributedString(attributed),
            nsString: attributed.string as NSString,
            totalLen: totalLen,
            fallbackFont: nil,
            fallbackColor: nil,
            attributed: attributed,
            in: rect,
            alignment: alignment ?? .left,
            ctx: ctx
        )
    }

    private static func drawTypesetLines(
        typesetter: CTTypesetter,
        nsString: NSString,
        totalLen: Int,
        fallbackFont: NSFont?,
        fallbackColor: CGColor?,
        attributed: NSAttributedString?,
        in rect: CGRect,
        alignment: NSTextAlignment,
        ctx: CGContext
    ) {
        let maxW = Double(rect.width)
        var offset = 0
        var curY = rect.minY

        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        defer { ctx.restoreGState() }

        while offset < totalLen {
            let count = CTTypesetterSuggestLineBreak(typesetter, offset, maxW)
            guard count > 0 else { break }

            let rawLine = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: count))
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let lineW = CGFloat(CTLineGetTypographicBounds(rawLine, &ascent, &descent, &leading))
            let lineH = max(1, ceil(ascent + descent + leading))

            if curY + lineH > rect.maxY + 0.5 {
                break
            }

            let nextOffset = offset + count
            let isLastVisibleLine = (curY + lineH * 2 > rect.maxY + 0.5)
            let drawLine: CTLine
            let drawW: CGFloat

            if isLastVisibleLine && nextOffset < totalLen {
                var tailEnd = totalLen
                let nlRange = nsString.range(of: "\n", options: [], range: NSRange(location: offset, length: totalLen - offset))
                if nlRange.location != NSNotFound {
                    tailEnd = max(nextOffset, nlRange.location)
                }
                let fullTailLine = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: max(count, tailEnd - offset)))
                let font = fallbackFont
                    ?? (attributed?.attribute(.font, at: offset, effectiveRange: nil) as? NSFont)
                    ?? fallbackFont12
                let cgColor = fallbackColor
                    ?? ((attributed?.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor) ?? .labelColor).cgColor
                let token = ellipsisToken(font: font, cgColor: cgColor)
                if let truncated = CTLineCreateTruncatedLine(fullTailLine, maxW, .end, token) {
                    drawLine = truncated
                    drawW = CGFloat(CTLineGetTypographicBounds(truncated, nil, nil, nil))
                } else {
                    drawLine = rawLine
                    drawW = lineW
                }
            } else {
                drawLine = rawLine
                drawW = lineW
            }

            let drawX: CGFloat = (alignment == .center)
                ? rect.minX + (rect.width - min(drawW, rect.width)) * 0.5
                : rect.minX
            ctx.textPosition = CGPoint(x: drawX, y: curY + ceil(ascent))
            CTLineDraw(drawLine, ctx)

            curY += lineH
            offset = nextOffset
            if isLastVisibleLine {
                break
            }
        }
    }
}
