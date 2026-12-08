// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Paste queue check for isolated debug runs (DECK_MEMOPT_SCENARIO=paste-queue).
// Changes and clears the shortcut while a queue runs and drags the capsule, and fails when the capsule
// shows another shortcut, when Deck takes a key it should leave alone, or when the capsule is not where
// it was put. With DECK_MEMOPT_OUTPUT set to a folder it also writes pictures of the capsule there.
// The windows stay behind the desktop, no key is pressed outside of this process, and the preferences
// are put back when the run ends.

import AppKit
import Carbon
import SwiftUI

@MainActor
enum PasteQueueCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    private static let queue = PasteQueueService.shared
    private static var problems: [String] = []

    static func run(output: String) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["DECK_MEMOPT_PASTEBOARD"] != nil, environment["CFFIXED_USER_HOME"] != nil else {
            throw Failure(description: "set DECK_MEMOPT_PASTEBOARD to a name and CFFIXED_USER_HOME to an empty folder; the queue writes to the clipboard")
        }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer {
            UserDefaults.standard.setPersistentDomain(savedPreferences ?? [:], forName: domain)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        NSApp.setActivationPolicy(.accessory)
        let folder = output.isEmpty ? nil : URL(fileURLWithPath: output, isDirectory: true)
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        let controller = PasteQueueHUDController.shared
        controller.createWindow()
        guard let capsule = controller.window else { throw Failure(description: "the capsule has no window") }
        hide(capsule)
        try await opening(capsule)
        try await shortcut(capsule, folder: folder)
        try await dragging(capsule)

        for problem in problems { print("PASTE_QUEUE_PROBLEM \(problem)") }
        guard problems.isEmpty else { throw Failure(description: "\(problems.count) problems") }
    }

    private static func expect(_ condition: Bool, _ problem: String) {
        if !condition { problems.append(problem) }
    }

    /// Behind the desktop, where the person's pointer does not reach it.
    private static func hide(_ window: NSWindow) {
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.ignoresMouseEvents = true
    }

    private static func settle() async throws {
        try await Task.sleep(for: .milliseconds(250))
    }

    private static func start(_ count: Int) {
        if queue.isQueueMode { queue.toggleQueueMode() }
        queue.toggleQueueMode()
        for index in 1...count { queue.addToQueue(AIChatPasteboard.clip("Clip \(index) of the queue, with a text that is too long for the capsule")) }
    }

    // MARK: - Shortcut

    private static let keys: [(name: String, code: Int)] = [("⌘⇧V", kVK_ANSI_V), ("⌘⇧B", kVK_ANSI_B), ("⌘⇧K", kVK_ANSI_K)]

    private static func shortcut(_ capsule: NSWindow, folder: URL?) async throws {
        DeckUserDefaults.queuePasteShortcut = .defaultQueuePaste
        start(9)
        try await answers("at first", taking: "⌘⇧V")
        try await picture(capsule, "first", folder)

        DeckUserDefaults.queuePasteShortcut = KeyboardShortcut(
            modifiersRawValue: NSEvent.ModifierFlags([.command, .shift]).rawValue, keyCode: UInt16(kVK_ANSI_B), displayKey: "B"
        )
        try await answers("after a change", taking: "⌘⇧B")
        try await picture(capsule, "changed", folder)

        try await clearInSettings()
        try await answers("after clearing", taking: nil)
        try await picture(capsule, "cleared", folder)

        DeckUserDefaults.queuePasteShortcut = KeyboardShortcut(
            modifiersRawValue: NSEvent.ModifierFlags([.command, .option, .control, .shift]).rawValue, keyCode: UInt16(kVK_Space), displayKey: "Space"
        )
        try await answers("after a new one", taking: nil, showing: "⌘⌥⌃⇧Space")
        try await picture(capsule, "long", folder)
    }

    /// What the capsule shows and what the event tap answers to each key.
    private static func answers(_ moment: String, taking taken: String?, showing: String? = nil) async throws {
        try await settle()
        let shown = elements().filter { $0.role == kAXStaticTextRole && $0.text.contains("⌘") }.map(\.text)
        let expected = (showing ?? taken).map { [$0] } ?? []
        expect(shown == expected, "\(moment), the capsule shows \(shown) instead of \(expected)")
        for key in keys {
            let left = queue.remainingCount
            let isTaken = press(key.code)
            try await settle()
            let hasPasted = queue.remainingCount == left - 1
            expect(isTaken == (key.name == taken), "\(moment), Deck \(isTaken ? "takes" : "lets through") \(key.name)")
            expect(hasPasted == (key.name == taken), "\(moment), \(key.name) \(hasPasted ? "pastes" : "does not paste") from the queue")
        }
    }

    /// Hands the event tap a key pressed with Command and Shift, and says whether it keeps the key from other apps.
    private static func press(_ code: Int) -> Bool {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true), let proxy = CGEventTapProxy(bitPattern: 1) else { return false }
        event.flags = [.maskCommand, .maskShift]
        // Deck passes over the keys it presses itself.
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let passed = PasteQueueService.handleEventTapCallback(proxy: proxy, type: .keyDown, event: event, refcon: Unmanaged.passUnretained(queue).toOpaque())
        return passed == nil
    }

    /// Presses the button next to the shortcut on the settings page.
    private static func clearInSettings() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 1_600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        hide(window)
        window.contentView = NSHostingView(rootView: KeyboardSettingsView())
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await settle()
        let name = NSLocalizedString("清除", comment: "Clear shortcut")
        // The shortcut of the queue is the last one on the page.
        guard let button = elements().last(where: { $0.role == kAXButtonRole && $0.text == name }),
              AXUIElementPerformAction(button.element, kAXPressAction as CFString) == .success else {
            throw Failure(description: "the settings page has no button that clears the shortcut")
        }
        try await settle()
        expect(DeckUserDefaults.queuePasteShortcut.isEmpty, "the settings page does not clear the shortcut")
    }

    /// What the windows of this process show, as assistive apps see it.
    private static func elements() -> [(element: AXUIElement, role: String, text: String)] {
        func value(_ element: AXUIElement, _ name: String) -> Any? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        func list(_ element: AXUIElement) -> [(element: AXUIElement, role: String, text: String)] {
            let text = [kAXValueAttribute, kAXDescriptionAttribute].lazy.compactMap { value(element, $0) as? String }.first { !$0.isEmpty }
            let children = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            return [(element, value(element, kAXRoleAttribute) as? String ?? "", text ?? "")] + children.flatMap(list)
        }
        return (value(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement] ?? []).flatMap(list)
    }

    private static func picture(_ capsule: NSWindow, _ name: String, _ folder: URL?) async throws {
        guard let folder else { return }
        try await AIChatWindowCheck.picture(of: capsule, over: .light, to: folder.appendingPathComponent("\(name).png"))
    }

    // MARK: - Place

    /// The first queue after a start of Deck shows the capsule where it was left.
    private static func opening(_ capsule: NSWindow) async throws {
        guard let visible = NSScreen.screens.last?.visibleFrame else { throw Failure(description: "there is no screen") }
        let place = NSPoint(x: visible.midX.rounded(), y: visible.midY.rounded())
        UserDefaults.standard.set(Double(place.x), forKey: PrefKey.pasteQueueHUDPositionX.rawValue)
        UserDefaults.standard.set(Double(place.y), forKey: PrefKey.pasteQueueHUDPositionY.rawValue)
        start(1)
        try await settle()
        expect(capsule.frame.origin == place, "left at \(place), the capsule opens at \(capsule.frame.origin)")
    }

    private static func dragging(_ capsule: NSWindow) async throws {
        DeckUserDefaults.queuePasteShortcut = .defaultQueuePaste
        start(9)
        try await settle()
        for (index, visible) in NSScreen.screens.map(\.visibleFrame).enumerated() {
            let place = NSPoint(x: visible.midX.rounded(), y: visible.midY.rounded())
            drag(capsule, to: place)
            try await settle()
            expect(capsule.frame.origin == place, "dragged to \(place) on screen \(index), the capsule is at \(capsule.frame.origin)")
            try await stays(capsule, "screen \(index)")

            for corner in [NSPoint(x: -9_000, y: -9_000), NSPoint(x: 9_000, y: 9_000)] {
                drag(capsule, to: corner)
                try await settle()
                expect(isOnScreen(capsule), "dragged to \(corner), the capsule leaves the screen at \(capsule.frame)")
                try await stays(capsule, "the edge")
            }
        }
    }

    /// Whatever the queue does, the capsule stays in its place, and the next queue finds it there.
    private static func stays(_ capsule: NSWindow, _ name: String) async throws {
        let origin = capsule.frame.origin
        func expectPlace(_ event: String) async throws {
            try await settle()
            expect(capsule.isVisible && capsule.frame.origin == origin, "on \(name), the capsule went from \(origin) to \(capsule.frame.origin) after \(event)")
        }
        _ = press(kVK_ANSI_V)
        try await expectPlace("pasting")
        queue.addToQueue(AIChatPasteboard.clip("Another clip \(UUID())"))
        try await expectPlace("adding a clip")
        queue.toggleQueueMode()
        expect(!capsule.isVisible, "the capsule stays when the queue ends")
        start(9)
        try await expectPlace("starting a new queue")
    }

    private static func isOnScreen(_ window: NSWindow) -> Bool {
        NSScreen.screens.contains { $0.visibleFrame.contains(window.frame) }
    }

    /// Presses on the text of the capsule, moves the pointer until the corner would be at `place`, and lets go.
    private static func drag(_ capsule: NSWindow, to place: NSPoint) {
        let start = capsule.frame.origin
        func send(_ type: NSEvent.EventType, _ progress: CGFloat) {
            let pointer = NSPoint(x: start.x + 90 + (place.x - start.x) * progress, y: start.y + 27 + (place.y - start.y) * progress)
            let event = NSEvent.mouseEvent(
                with: type, location: capsule.convertPoint(fromScreen: pointer), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: capsule.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )
            if let event { capsule.sendEvent(event) }
        }
        send(.leftMouseDown, 0)
        for step in 1...10 { send(.leftMouseDragged, CGFloat(step) / 10) }
        send(.leftMouseUp, 1)
    }
}
#endif
