// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// First-launch guide for isolated debug runs (DECK_MEMOPT_SCENARIO=welcome).
// Shows every step, and the guide beside a window that stands in for System Settings, behind the desktop. Fails when a step
// does not fit the window or the guide does not follow. With DECK_MEMOPT_OUTPUT set to a folder it also writes pictures there.
// DECK_MEMOPT_RUN=try opens the guide in front, to be used by hand.

import AppKit
import SwiftUI

@MainActor
enum WelcomeWindowCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    /// Below the icons of the desktop, where nothing is in the way of the person.
    private static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 10)

    static func run(output: String) async throws {
        let controller = WelcomeWindowController.shared
        guard let window = controller.window, let content = window.contentView else { throw Failure(description: "no window") }
        ClipboardMigration.shared.show(["paste": .ready(count: 1_284), "maccy": .ready(count: 312)])

        if ProcessInfo.processInfo.environment["DECK_MEMOPT_RUN"] == "try" {
            controller.show()
            // Showing it looks for other clipboard apps, and finds none under the empty home folder.
            try await Task.sleep(for: .seconds(1))
            ClipboardMigration.shared.show(["paste": .ready(count: 1_284), "maccy": .ready(count: 312)])
            repeat {
                try await Task.sleep(for: .seconds(1))
            } while window.isVisible || window.isMiniaturized || MainWindowController.shared.window?.isVisible == true
            return
        }

        let folder = output.isEmpty ? nil : URL(fileURLWithPath: output, isDirectory: true)
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        window.level = level
        window.collectionBehavior = [.canJoinAllSpaces, .stationary]
        window.center()
        window.orderFrontRegardless()

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            for (index, step) in WelcomeModel.Step.allCases.enumerated() {
                controller.model.show(step)
                try await Task.sleep(for: .seconds(step == .permission ? 2.4 : 0.9))
                let needed = NSHostingView(rootView: WelcomeView(model: controller.model).card.settingsMenuHost().frame(width: WelcomeView.size.width)).fittingSize
                guard needed.height <= WelcomeView.size.height, content.bounds.size == WelcomeView.size else {
                    throw Failure(description: "\(step): needs \(needed), has \(content.bounds.size)")
                }
                if step == .welcome {
                    // Cut off, it is as wide as the room it has, which is less than it needs when it is as small as it may get.
                    let line = NSHostingView(rootView: WelcomeLegalNotice.line.fixedSize()).fittingSize.width
                    guard WelcomeLegalNotice.shownWidth >= line * WelcomeLegalNotice.smallestScale - 1 else {
                        throw Failure(description: "the line about the agreement needs \(line), has \(WelcomeLegalNotice.shownWidth)")
                    }
                }
                if let folder {
                    try await AIChatWindowCheck.picture(of: window, over: .grey, to: folder.appendingPathComponent("\(name)-\(index)-\(step).png"))
                }
            }
        }
        NSApp.appearance = nil

        if let folder, ProcessInfo.processInfo.environment["DECK_MEMOPT_RUN"] == "film" {
            controller.model.show(.welcome)
            try await Task.sleep(for: .seconds(1))
            try await AIChatWindowCheck.film(of: window, in: window.frame, over: .grey, for: 0.8, to: folder.appendingPathComponent("film-setup")) {
                controller.model.next()
            }
            controller.model.show(.permission)
            try await AIChatWindowCheck.film(of: window, in: window.frame, over: .grey, for: 5, to: folder.appendingPathComponent("film-permission")) {}
        }

        try await checkGuide(from: window, folder: folder)
        window.orderOut(nil)
    }

    private static var permission = PastePermission.missing
    private static var wasForgotten = false

    private static func checkGuide(from window: NSWindow, folder: URL?) async throws {
        let guide = AccessibilityGuide.shared
        let settings = NSWindow(
            contentRect: NSRect(x: window.frame.minX - 300, y: window.frame.minY + 120, width: 720, height: 520),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        settings.isReleasedWhenClosed = false
        settings.level = level
        settings.collectionBehavior = window.collectionBehavior
        settings.orderFrontRegardless()
        defer { settings.orderOut(nil) }

        var isFinished = false
        guide.surroundings.level = NSWindow.Level(rawValue: level.rawValue + 1)
        guide.surroundings.openSettings = {}
        guide.surroundings.isSettingsInFront = { true }
        guide.surroundings.mayStay = { true }
        guide.surroundings.settingsFrame = { settings.isVisible ? settings.frame : nil }
        guide.surroundings.permission = { permission }
        guide.surroundings.mouseDown = { false }
        guide.surroundings.forget = { wasForgotten = true }
        let films = folder != nil && ProcessInfo.processInfo.environment["DECK_MEMOPT_RUN"] == "film"
        let icon = CGRect(x: window.frame.midX - 36, y: window.frame.maxY - 160, width: 72, height: 72)

        // The person goes to another app before System Settings is in front. The icon does not stay on the screen.
        guide.surroundings.isSettingsInFront = { false }
        guide.surroundings.mayStay = { false }
        guide.start(from: icon)
        try await Task.sleep(for: .seconds(1))
        guard guide.flightWindows.allSatisfy({ !$0.isVisible }), guide.window?.alphaValue ?? 1 < 0.1 else {
            throw Failure(description: "the icon waits over another app")
        }
        guide.stop()
        guide.surroundings.isSettingsInFront = { true }
        guide.surroundings.mayStay = { true }

        if let folder, films {
            let area = window.frame.union(settings.frame).insetBy(dx: -20, dy: -120)
            try await AIChatWindowCheck.film(of: window, and: { guide.flightWindows + [guide.window].compactMap { $0 } }, in: area, over: .grey, for: 2.6, to: folder.appendingPathComponent("film-flight")) {
                guide.start(from: icon) { isFinished = true }
            }
        } else {
            guide.start(from: icon) { isFinished = true }
        }
        try await Task.sleep(for: .seconds(2.5))
        guard let panel = guide.window, panel.isVisible else { throw Failure(description: "the guide did not appear") }
        if #available(macOS 27.3, *) {
            guard !hasDragTile(panel.contentView) else { throw Failure(description: "System Settings no longer accepts dragged apps") }
        } else {
            guard hasDragTile(panel.contentView) else { throw Failure(description: "the guide has no draggable app") }
        }
        try expect(panel.frame.insetBy(dx: AccessibilityGuideView.margin, dy: AccessibilityGuideView.margin), beside: settings.frame)
        if let folder {
            for backdrop in [AIChatWindowCheck.Backdrop.light, .dark, .white] {
                panel.appearance = NSAppearance(named: backdrop.appearance)
                try await Task.sleep(for: .seconds(1.2))
                try await AIChatWindowCheck.picture(of: panel, over: backdrop, to: folder.appendingPathComponent("guide-\(backdrop.rawValue).png"))
            }
        }

        // System Settings gets a little higher when its content is there. The guide stays.
        let resting = panel.frame
        settings.setFrame(NSRect(x: settings.frame.minX, y: settings.frame.minY - 9, width: settings.frame.width, height: settings.frame.height + 18), display: true)
        try await Task.sleep(for: .milliseconds(700))
        guard panel.frame == resting else { throw Failure(description: "the guide jumped from \(resting) to \(panel.frame)") }

        settings.setFrameOrigin(NSPoint(x: settings.frame.minX + 90, y: settings.frame.minY + 40))
        try await Task.sleep(for: .seconds(1))
        try expect(panel.frame.insetBy(dx: AccessibilityGuideView.margin, dy: AccessibilityGuideView.margin), beside: settings.frame)

        if guide.surroundings.usesAddButton {
            permission = .limited
            guide.drop()
            try await Task.sleep(for: .seconds(2.2))
            guard !wasForgotten, !guide.asksForAnotherDrop, !isFinished, panel.isVisible else {
                throw Failure(description: "limited access was reset or treated as a successful paste grant")
            }
            if let folder {
                try await AIChatWindowCheck.picture(of: panel, over: .white, to: folder.appendingPathComponent("guide-limited.png"))
            }
            permission = .granted
            try await Task.sleep(for: .milliseconds(700))
            guard isFinished, guide.window == nil else { throw Failure(description: "the guide did not finish after allowing keystrokes") }

            // Exercise the older drag and retry path on new systems too.
            permission = .missing
            isFinished = false
            guide.surroundings.usesAddButton = false
            guide.start { isFinished = true }
            try await Task.sleep(for: .seconds(1))
        }
        guard let dragPanel = guide.window, hasDragTile(dragPanel.contentView) else { throw Failure(description: "missing drag tile") }
        guide.drop()
        try await Task.sleep(for: .seconds(2.2))
        guard wasForgotten, guide.asksForAnotherDrop else { throw Failure(description: "the guide said nothing after a drop without effect") }
        if let folder {
            try await AIChatWindowCheck.picture(of: dragPanel, over: .dark, to: folder.appendingPathComponent("guide-again.png"))
        }

        permission = .granted
        try await Task.sleep(for: .milliseconds(700))
        guard isFinished, guide.window == nil else { throw Failure(description: "the guide stayed after the permission was given") }
        permission = .missing
        guide.surroundings.usesAddButton = PastePermission.pane == .protectionOverride
        guide.start()
        try await Task.sleep(for: .seconds(1))
        settings.orderOut(nil)
        try await Task.sleep(for: .seconds(3))
        guard guide.window == nil else { throw Failure(description: "the guide stayed after System Settings was closed") }
    }

    private static func hasDragTile(_ view: NSView?) -> Bool {
        guard let view else { return false }
        return view is AppDragView || view.subviews.contains { hasDragTile($0) }
    }

    private static func expect(_ guide: CGRect, beside settings: CGRect) throws {
        guard abs(guide.maxY - (settings.minY - GuidePlacement.gap)) <= 1
            || abs(guide.minY - (settings.maxY + GuidePlacement.gap)) <= 1 || settings.contains(guide) else {
            throw Failure(description: "the guide is at \(guide), System Settings at \(settings)")
        }
    }
}
#endif
