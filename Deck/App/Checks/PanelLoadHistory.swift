// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import UniformTypeIdentifiers

/// The history that `PanelLoadCheck` scrolls: mostly pictures as screenshots and browsers copy them, with text of
/// every kind between them. It is the same on every run.
@MainActor
enum PanelLoadHistory {
    static let count = 600

    static func build(manager: DeckSQLManager) async throws {
        guard MemOptBenchmark.dbCounts((manager.getStorageDirectory() as NSString).appendingPathComponent("Deck.sqlite3")).items == 0 else {
            throw PanelLoadCheck.Failure(description: "the isolated history is not empty")
        }
        let now = Int64(Date().timeIntervalSince1970)
        // The oldest first, as they would have been copied.
        for batch in stride(from: 0, to: count, by: 12) {
            let clips = await Self.clips(batch..<min(count, batch + 12))
            for (offset, clip) in clips.enumerated() {
                let snapshot = ClipboardItem.PasteboardSnapshot(
                    items: [.init(types: [clip.type], dataByType: [clip.type: clip.data], stringByType: clip.text.map { [clip.type: $0] } ?? [:])],
                    fileURLPaths: [], fallbackImageData: nil, timestamp: now - Int64(count - batch - offset) * 60,
                    appPath: clip.app, appName: (clip.app as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: ""), changeCount: 0
                )
                guard let item = ClipboardItem(snapshot: snapshot), await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
                    throw PanelLoadCheck.Failure(description: "could not store clip \(batch + offset)")
                }
            }
        }
        print("PANEL_HISTORY \(count)")
    }

    @concurrent nonisolated private static func clips(_ indices: Range<Int>) async -> [Clip] {
        await withTaskGroup(of: (Int, Clip).self) { group in
            for index in indices { group.addTask { (index, clip(index)) } }
            var clips: [(Int, Clip)] = []
            for await clip in group { clips.append(clip) }
            return clips.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// The same numbers on every run.
    nonisolated private struct Random {
        var state: UInt64

        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return state >> 16
        }

        mutating func int(_ upper: Int) -> Int { Int(next() % UInt64(upper)) }
    }

    nonisolated private struct Clip: Sendable {
        let type: String
        let data: Data
        let text: String?
        let app: String
    }

    nonisolated private static let apps = [
        "/System/Applications/Notes.app", "/System/Applications/Mail.app", "/System/Applications/Utilities/Terminal.app",
        "/System/Applications/Preview.app", "/System/Applications/Messages.app", "/System/Applications/TextEdit.app"
    ]

    nonisolated private static func clip(_ index: Int) -> Clip {
        let app = apps[index % apps.count]
        // Two of three are pictures, unless PANEL_LOAD_TEXT_ONLY asks for text alone.
        if index % 3 != 0, ProcessInfo.processInfo.environment["PANEL_LOAD_TEXT_ONLY"] == nil {
            let isPhoto = index % 5 == 0
            let pictureIndex = index - (index + 2) / 3
            let size = [(2880, 1800), (1512, 982), (1200, 1600), (640, 480), (3840, 2160), (900, 300)][pictureIndex % 6]
            let type = isPhoto ? UTType.jpeg : .png
            return Clip(type: type.identifier, data: picture(index, width: size.0, height: size.1, as: type), text: nil, app: app)
        }
        let text = texts[index / 3 % texts.count].replacingOccurrences(of: "{n}", with: "\(index)")
        return Clip(type: NSPasteboard.PasteboardType.string.rawValue, data: Data(text.utf8), text: text, app: app)
    }

    /// A window with lines of text, or a noisy photo.
    nonisolated private static func picture(_ index: Int, width: Int, height: Int, as type: UTType) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        var random = Random(state: UInt64(index + 1) &* 0x9E37_79B9_7F4A_7C15)
        let hue = CGFloat(index % 24) / 24
        let top = CGColor(srgbRed: hue, green: 0.45 + hue / 3, blue: 1 - hue, alpha: 1)
        let bottom = CGColor(srgbRed: 1 - hue, green: 0.8, blue: hue, alpha: 1)
        let gradient = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        if type == .jpeg {
            for _ in 0..<(width * height / 900) {
                context.setFillColor(CGColor(srgbRed: CGFloat(random.int(256)) / 255, green: CGFloat(random.int(256)) / 255, blue: CGFloat(random.int(256)) / 255, alpha: 0.35))
                context.fill(CGRect(x: random.int(width), y: random.int(height), width: 8 + random.int(60), height: 8 + random.int(60)))
            }
        } else {
            context.setFillColor(CGColor(gray: 1, alpha: 0.94))
            context.fill(CGRect(x: width / 12, y: height / 12, width: width * 10 / 12, height: height * 10 / 12))
            let font = CTFontCreateWithName("Menlo" as CFString, CGFloat(max(12, height / 60)), nil)
            let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 0.15, alpha: 1)] as CFDictionary
            var y = height * 10 / 12
            while y > height / 10 {
                let words = (0..<(6 + random.int(9))).map { _ in String(random.next() % 99_999_999, radix: 36) }.joined(separator: " ")
                context.textPosition = CGPoint(x: width / 10, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, "\(index) \(words)" as CFString, attributes)), context)
                y -= max(18, height / 36)
            }
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    nonisolated private static let texts: [String] = [
        "Meeting notes {n}\n\nAgreed to ship the invoice template on Friday. Budget stays at 4,000 EUR and the next review is on Tuesday afternoon with everyone who worked on it.",
        "会议纪要 {n}：周五之前确认报价，下周二开始排期。负责人：小林。需要准备的材料包括合同草稿、上季度的数据以及客户的反馈意见，整理好之后发到群里。",
        "func greet(_ name: String) -> String {\n    let count = {n}\n    guard !name.isEmpty else { return \"Hello\" }\n    return \"Hello, \\(name) \\(count)\"\n}\n\nprint(greet(\"Deck\"))",
        "#FF6B{n}",
        "ssh deploy@203.0.113.7 -p 2222 # {n}",
        "# Release {n}\n\n- Faster search\n- **Bold** and `code` in cards\n- [Link](https://example.com/{n})\n\n> Quoted line\n\n1. First\n2. Second",
        "128 * {n} + 46 / 2",
        "{\"id\": {n}, \"name\": \"Deck\", \"items\": [1, 2, 3], \"nested\": {\"a\": true, \"b\": null}}",
        "Lorem ipsum dolor sit amet {n}, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat. Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur.",
        "SELECT id, name FROM clips WHERE created > {n} ORDER BY created DESC LIMIT 50;"
    ]
}
#endif
