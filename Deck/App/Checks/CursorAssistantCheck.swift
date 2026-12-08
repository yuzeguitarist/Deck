// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Cursor assistant for isolated debug runs (DECK_MEMOPT_SCENARIO=cursor-assistant).
// Asks for the insertion point of text fields of its own through the accessibility interface, as for those of any other app,
// and compares the answer with where AppKit draws it. Then shows the list there. Everything stays behind the desktop. With
// DECK_MEMOPT_OUTPUT set to a folder it writes pictures of the list. Needs the accessibility permission, or is skipped.

import AppKit

@MainActor
enum CursorAssistantCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    private static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 10)

    static func run(manager: DeckSQLManager, output: String) async throws {
        NSApp.setActivationPolicy(.accessory)
        let controller = CursorAssistantController.shared
        controller.level = level
        let items = try await sampleItems(manager)

        for screen in NSScreen.screens {
            for (text, position) in [("First line\nSecond line of text\n", 18), ("First line\nSecond line of text\n", 31), ("Some words", 10), ("Some words", 0), ("", 0)] {
                let window = NSWindow(
                    contentRect: NSRect(x: screen.visibleFrame.minX + 200, y: screen.visibleFrame.midY, width: 420, height: 160),
                    styleMask: .titled, backing: .buffered, defer: false
                )
                window.isReleasedWhenClosed = false
                window.level = level
                window.collectionBehavior = [.canJoinAllSpaces, .stationary]
                let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 160))
                view.font = .systemFont(ofSize: 14)
                view.string = text
                window.contentView = view
                window.orderFrontRegardless()
                window.makeFirstResponder(view)
                // The keyboard stays with the person, so the app has to be told what would have it.
                NSApp.setAccessibilityApplicationFocusedUIElement(view)
                view.setSelectedRange(NSRange(location: position, length: 0))
                defer { window.orderOut(nil) }

                guard AXIsProcessTrusted() else {
                    print("CURSOR_ASSISTANT skipped: no accessibility permission")
                    return
                }
                let place = await CaretLocator.locate(in: ProcessInfo.processInfo.processIdentifier)
                let drawn = view.firstRect(forCharacterRange: NSRange(location: position, length: 0), actualRange: nil)
                guard case .caret(let caret) = place, abs(caret.minX - drawn.minX) <= 2, abs(caret.minY - drawn.minY) <= 2, abs(caret.height - drawn.height) <= 4 else {
                    throw Failure(description: "character \(position) of “\(text)”: found \(String(describing: place)), drawn at \(drawn)")
                }
                controller.show(items, at: caret)
                guard let list = controller.window?.frame, screen.visibleFrame.contains(list),
                      abs(list.maxY - (caret.minY - CaretGeometry.gap)) <= 1 || abs(list.minY - (caret.maxY + CaretGeometry.gap)) <= 1 else {
                    throw Failure(description: "the list is at \(String(describing: controller.window?.frame)), the insertion point at \(caret)")
                }
            }
        }

        guard !output.isEmpty, let window = controller.window else { return }
        let folder = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for backdrop in [AIChatWindowCheck.Backdrop.light, .white, .dark] {
            window.appearance = NSAppearance(named: backdrop.appearance)
            try await Task.sleep(for: .milliseconds(1_300))
            let frame = window.frame.insetBy(dx: -40, dy: -40)
            try await AIChatWindowCheck.picture(of: window, in: frame, over: backdrop.image(size: frame.size), to: folder.appendingPathComponent("list-\(backdrop.rawValue).png"))
        }
        window.orderOut(nil)
    }

    private static func sampleItems(_ manager: DeckSQLManager) async throws -> [ClipboardItem] {
        func item(_ type: PasteboardType, _ data: Data, _ text: String, app: String) -> ClipboardItem {
            let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app)?.resolvingSymlinksInPath().path ?? ""
            return ClipboardItem(
                pasteboardType: type, data: data, previewData: nil, timestamp: Int64(Date().timeIntervalSince1970), appPath: path, appName: "", searchText: text,
                contentLength: text.count, tagId: -1
            )
        }
        func text(_ string: String, _ app: String) -> ClipboardItem { item(.string, Data(string.utf8), string, app: app) }
        return [
            text("Launch is at 10 on Friday. Coffee first? I can bring the good beans from the corner shop.", "com.apple.MobileSMS"),
            text("https://deckclip.app", "com.apple.Safari"),
            text("func launch() async {\n    await store.load()\n}", "com.apple.dt.Xcode"),
            text("#2F8CFF", "com.apple.DigitalColorMeter"),
            item(.png, try AIChatWindowCheck.samplePicture(), "", app: "com.apple.Preview")
        ]
    }
}
#endif
