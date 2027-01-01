// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Long texts below bars (DECK_MEMOPT_SCENARIO=panel): the notes of an update and a plain text begin at their first
// line, end after their last one, and reach from edge to edge of their window. Their scroll bars end at the bars and
// are never blurred.

import AppKit
import SwiftUI

extension PanelCheck {
    static func longTexts() async throws {
        let lines = (1...80).map { "- Item \($0) of a long list, which goes on below the bar of the window" }.joined(separator: "\n")
        guard let page = URL(string: "https://deckclip.app") else { throw Failure(description: "no address") }
        let controller = UpdatePromptWindowController.shared
        controller.load(UpdateInfo(
            version: SemVer(9, 0, 0), tag: "v9.0.0", releasePageURL: page, downloadURL: page, releaseNotes: "# Notes\n\n" + lines, publishedAt: nil,
            assetName: "Deck.dmg", assetSHA256: "", assetSize: 0, assetVersionTag: "9.0.0"
        ))
        guard let notes = controller.window else { throw Failure(description: "no update window") }
        try await expectWhole("the update window", notes)

        let plain = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 290), styleMask: .borderless, backing: .buffered, defer: false)
        plain.isReleasedWhenClosed = false
        plain.contentView = NSHostingView(rootView: LargeTextPreviewView(text: lines, totalLength: lines.count, ends: PreviewChromeMetrics.scrollEnds(top: 0)))
        try await expectWhole("a plain text", plain)

        let wide = String(repeating: "wide ", count: 60) + "\n"
        for top in [0, PreviewChromeMetrics.infoBarHeight] {
            let code = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 290), styleMask: .borderless, backing: .buffered, defer: false)
            code.isReleasedWhenClosed = false
            code.contentView = NSHostingView(rootView: CodeTextView(
                text: String(repeating: wide, count: 80), language: .unknown, ends: PreviewChromeMetrics.scrollEnds(top: top)
            ))
            try await expectClearScrollers("code below a bar of \(top)", code)
        }
    }

    private static func expectClearScrollers(_ name: String, _ window: NSWindow) async throws {
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.orderFrontRegardless()
        defer { window.close() }
        try await settle()
        guard let content = window.contentView, let scroll = scrollView(in: content), let across = scroll.horizontalScroller, let down = scroll.verticalScroller,
              let blur = scroll.subviews.firstIndex(where: { $0 is ScrollEndsBlur }) else { throw Failure(description: "\(name) has no scroll bars or blur") }
        expect(abs(scroll.contentView.bounds.minY + scroll.contentInsets.top) < 1, "\(name) does not begin at its first line")
        expect(scroll.subviews[blur].frame == scroll.bounds, "\(name) is blurred in \(scroll.subviews[blur].frame) of \(scroll.bounds)")
        for (kind, scroller) in [("across", across), ("down", down)] {
            let end = scroll.convert(scroller.bounds, from: scroller).maxY
            expect(abs(scroll.bounds.height - PreviewChromeMetrics.infoBarHeight - end) < 1, "\(name): the scroll bar \(kind) ends at \(end) of \(scroll.bounds.height)")
            expect((scroll.subviews.firstIndex(of: scroller) ?? 0) > blur, "\(name): the scroll bar \(kind) is blurred")
        }
    }

    private static func expectWhole(_ name: String, _ window: NSWindow) async throws {
        let level = window.level
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.orderFrontRegardless()
        defer {
            window.close()
            window.level = level
        }
        try await settle()
        guard let content = window.contentView, let scroll = scrollView(in: content), let text = scroll.documentView as? NSTextView,
              let layout = text.layoutManager, let container = text.textContainer else { throw Failure(description: "\(name) has no text") }
        let frame = scroll.convert(scroll.bounds, to: nil)
        expect(frame == NSRect(origin: .zero, size: window.frame.size), "\(name): the text fills \(frame) of a window of \(window.frame.size)")
        expect(abs(scroll.contentView.bounds.minY + scroll.contentInsets.top) < 1, "\(name) does not begin at its first line")
        let rest = text.frame.height - layout.usedRect(for: container).height - text.textContainerInset.height * 2
        expect(abs(rest) < 2, "\(name): \(Int(rest)) points of nothing after the last line")
    }

    static func scrollView(in view: NSView) -> NSScrollView? {
        view as? NSScrollView ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
#endif
