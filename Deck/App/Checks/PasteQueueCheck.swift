// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Paste queue check for isolated debug runs (DECK_MEMOPT_SCENARIO=paste-queue).
// Changes and clears the shortcut while a queue runs and drags the capsule, and fails when the capsule
// shows another shortcut, when Deck takes a key it should leave alone, or when the capsule is not where
// it was put. With DECK_MEMOPT_OUTPUT set to a folder it also writes pictures of the capsule there.
// The windows stay behind the desktop, no key is pressed outside of this process, and the preferences
// are put back when the run ends.

import AppKit
import Carbon
import CoreImage
import SwiftUI

@MainActor
enum PasteQueueCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static let queue = PasteQueueService.shared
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
        if let run = environment["DECK_MEMOPT_RUN"], run.hasPrefix("preview") {
            try await previews(capsule, run: run, folder)
            return try finish()
        }
        try await opening(capsule)
        try await shortcut(capsule, folder: folder)
        try await dragging(capsule)
        try await pasteStack(capsule, folder: folder)
        try await previews(capsule, run: "preview", folder)
        try finish()
    }

    private static func finish() throws {
        for problem in problems { print("PASTE_QUEUE_PROBLEM \(problem)") }
        guard problems.isEmpty else { throw Failure(description: "\(problems.count) problems") }
    }

    static func expect(_ condition: Bool, _ problem: String) {
        if !condition { problems.append(problem) }
    }

    /// Behind the desktop, where the person's pointer does not reach it.
    static func hide(_ window: NSWindow) {
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.ignoresMouseEvents = true
    }

    static func settle() async throws {
        try await Task.sleep(for: .milliseconds(250))
    }

    private static func start(_ count: Int) {
        if queue.isQueueMode { queue.toggleQueueMode() }
        queue.toggleQueueMode()
        for index in 1...count { queue.addToQueue(AIChatPasteboard.clip("Clip \(index) of the queue, with a text that is too long for the capsule")) }
    }

    // MARK: - Shortcut

    private static let keys: [(name: String, code: Int)] = [("⇧⌘V", kVK_ANSI_V), ("⇧⌘B", kVK_ANSI_B), ("⇧⌘K", kVK_ANSI_K)]

    private static func shortcut(_ capsule: NSWindow, folder: URL?) async throws {
        DeckUserDefaults.queuePasteShortcut = .defaultQueuePaste
        start(9)
        try await answers("at first", taking: "⇧⌘V")
        try await picture(capsule, "first", folder)

        DeckUserDefaults.queuePasteShortcut = KeyboardShortcut(
            modifiersRawValue: NSEvent.ModifierFlags([.command, .shift]).rawValue, keyCode: UInt16(kVK_ANSI_B), displayKey: "B"
        )
        try await answers("after a change", taking: "⇧⌘B")
        try await picture(capsule, "changed", folder)

        try await clearInSettings(folder: folder)
        try await answers("after clearing", taking: nil)
        try await picture(capsule, "cleared", folder)

        DeckUserDefaults.queuePasteShortcut = KeyboardShortcut(
            modifiersRawValue: NSEvent.ModifierFlags([.command, .option, .control, .shift]).rawValue, keyCode: UInt16(kVK_Space), displayKey: "Space"
        )
        try await answers("after a new one", taking: nil, showing: "⌃⌥⇧⌘Space")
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
    private static func clearInSettings(folder: URL?) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 1_600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        hide(window)
        window.contentView = NSHostingView(rootView: KeyboardSettingsView())
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await settle()

        if let folder {
            try await renderSettingsWindowBothAppearances(name: "settings-keyboard", folder: folder)
        }

        let name = NSLocalizedString("清除", comment: "Clear shortcut")
        // The shortcut of the queue is the last one on the page.
        guard let button = elements().last(where: { $0.role == kAXButtonRole && $0.text == name }),
              button.press() else {
            throw Failure(description: "the settings page has no button that clears the shortcut")
        }
        try await settle()
        expect(DeckUserDefaults.queuePasteShortcut.isEmpty, "the settings page does not clear the shortcut")
    }

    private struct AccessibilityNode {
        let role: String
        let text: String
        let press: () -> Bool
    }

    /// What the windows of this process show, as assistive apps see it.
    ///
    /// Uses `AXUIElementCreateApplication(getpid())` when the display session is unlocked, and falls
    /// back to in-process `NSApp.windows` `NSAccessibility` traversal when macOS screen-lock curtains
    /// out-of-process AX window queries.
    private static func elements() -> [AccessibilityNode] {
        let ipcNodes = elementsViaAXIPC()
        if !ipcNodes.isEmpty {
            return ipcNodes
        }
        return elementsInProcess()
    }

    private static func elementsViaAXIPC() -> [AccessibilityNode] {
        func value(_ element: AXUIElement, _ name: String) -> Any? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        var seen = Set<UInt>()
        func list(_ element: AXUIElement, depth: Int) -> [AccessibilityNode] {
            let role = value(element, kAXRoleAttribute) as? String ?? ""
            guard role != kAXApplicationRole, depth <= 24 else { return [] }
            guard seen.insert(CFHash(element)).inserted else { return [] }
            let text = [kAXValueAttribute, kAXDescriptionAttribute]
                .lazy
                .compactMap { value(element, $0) as? String }
                .first { !$0.isEmpty } ?? ""
            let node = AccessibilityNode(role: role, text: text) {
                AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
            }
            let children = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            return [node] + children.flatMap { list($0, depth: depth + 1) }
        }
        let windows = value(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement] ?? []
        return windows.flatMap { list($0, depth: 0) }
    }

    private static func elementsInProcess() -> [AccessibilityNode] {
        var seen = Set<ObjectIdentifier>()
        func walk(_ obj: AnyObject, depth: Int) -> [AccessibilityNode] {
            guard depth <= 32, seen.insert(ObjectIdentifier(obj)).inserted else { return [] }
            let role = (obj.accessibilityRole?() ?? nil)?.rawValue ?? ""
            let valueSel = NSSelectorFromString("accessibilityValue")
            let rawValue: String? = if let nsObj = obj as? NSObject, nsObj.responds(to: valueSel) {
                nsObj.perform(valueSel)?.takeUnretainedValue() as? String
            } else {
                nil
            }
            let rawLabel = obj.accessibilityLabel?() ?? nil
            let rawTitle = obj.accessibilityTitle?() ?? nil
            var children = (obj.accessibilityChildren?() ?? nil) ?? []

            if children.isEmpty, let view = obj as? NSView {
                children = view.subviews
            } else if children.isEmpty, let window = obj as? NSWindow, let contentView = window.contentView {
                children = [contentView]
            }

            let text = [rawValue, rawLabel, rawTitle]
                .compactMap { $0 }
                .first { !$0.isEmpty } ?? ""
            let node = AccessibilityNode(role: role, text: text) {
                obj.accessibilityPerformPress?() == true
            }
            var nodes = [node]
            for child in children {
                nodes.append(contentsOf: walk(child as AnyObject, depth: depth + 1))
            }
            return nodes
        }
        return NSApp.windows.filter(\.isVisible).flatMap { walk($0, depth: 0) }
    }

    private static var isDisplaySessionLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let locked = session["CGSSessionScreenIsLocked"] as? NSNumber else {
            return false
        }
        return locked.boolValue
    }

    private static func picture(_ capsule: NSWindow, _ name: String, _ folder: URL?) async throws {
        guard let folder else { return }
        let url = folder.appendingPathComponent("\(name).png")
        let previousAppearance = capsule.appearance
        capsule.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(100))
        defer { capsule.appearance = previousAppearance }
        if !isDisplaySessionLocked {
            do {
                try await AIChatWindowCheck.picture(of: capsule, over: .light, to: url)
                return
            } catch {}
        }
        try renderWindowOverBackdrop(capsule, backdrop: .light, padding: 24, cornerRadius: PasteQueueHUDMetrics.outerCornerRadius, to: url)
    }

    private static func pictureBothAppearances(_ capsule: NSWindow, _ name: String, _ folder: URL?) async throws {
        guard let folder else { return }
        let screenFrame = capsule.screen?.frame ?? capsule.frame
        let padded = capsule.frame.insetBy(dx: -24, dy: -24).intersection(screenFrame)
        let captureFrame = padded.width >= capsule.frame.width && padded.height >= capsule.frame.height ? padded : capsule.frame

        for (backdrop, suffix) in [(AIChatWindowCheck.Backdrop.light, "light"), (.dark, "dark")] {
            capsule.appearance = NSAppearance(named: backdrop.appearance)
            try await Task.sleep(for: .milliseconds(160))
            let url = folder.appendingPathComponent("\(name)-\(suffix).png")
            if !isDisplaySessionLocked {
                do {
                    try await AIChatWindowCheck.picture(
                        of: capsule,
                        in: captureFrame,
                        over: backdrop.image(size: captureFrame.size),
                        to: url
                    )
                    continue
                } catch {}
            }
            try renderWindowOverBackdrop(capsule, backdrop: backdrop, padding: 24, cornerRadius: PasteQueueHUDMetrics.outerCornerRadius, to: url)
        }
        capsule.appearance = nil
    }

    private static func renderSettingsWindowBothAppearances(name: String, folder: URL) async throws {
        let previewWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 1_320), styleMask: .borderless, backing: .buffered, defer: false)
        previewWindow.isReleasedWhenClosed = false
        hide(previewWindow)
        defer { previewWindow.orderOut(nil) }

        for (backdrop, suffix) in [(AIChatWindowCheck.Backdrop.light, "light"), (.dark, "dark")] {
            let appearance = NSAppearance(named: backdrop.appearance)
            previewWindow.appearance = appearance
            previewWindow.backgroundColor = backdrop == .dark
                ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.125, alpha: 1)
                : NSColor(srgbRed: 0.965, green: 0.965, blue: 0.973, alpha: 1)
            previewWindow.contentView = NSHostingView(
                rootView: KeyboardSettingsView()
                    .background(backdrop == .dark ? Color(nsColor: NSColor(srgbRed: 0.118, green: 0.118, blue: 0.125, alpha: 1)) : SettingsColors.background)
                    .environment(\.colorScheme, backdrop == .dark ? .dark : .light)
            )
            previewWindow.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(220))
            let url = folder.appendingPathComponent("\(name)-\(suffix).png")
            try renderWindowOverBackdrop(previewWindow, backdrop: backdrop, padding: 0, cornerRadius: 0, to: url)
        }
    }

    /// In-process Retina `@2x` fallback renderer used when macOS screen-lock blocks ScreenCaptureKit.
    private static func renderWindowOverBackdrop(
        _ window: NSWindow,
        backdrop: AIChatWindowCheck.Backdrop,
        padding: CGFloat,
        cornerRadius: CGFloat,
        to url: URL
    ) throws {
        // Of the capsule's window only the capsule, without the room for its shadow.
        guard let contentView = window.contentView?.subviews.first(where: { $0 is PasteQueueHUDSurfaceView }) ?? window.contentView else {
            throw Failure(description: "window has no contentView for capture")
        }
        contentView.layoutSubtreeIfNeeded()
        window.displayIfNeeded()

        let contentSize = contentView.bounds.size
        let totalSize = CGSize(width: contentSize.width + padding * 2, height: contentSize.height + padding * 2)
        let scale: CGFloat = 2.0
        let pixelWidth = max(1, Int((totalSize.width * scale).rounded()))
        let pixelHeight = max(1, Int((totalSize.height * scale).rounded()))

        guard let canvasRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw Failure(description: "could not allocate capture bitmap")
        }
        canvasRep.size = totalSize

        var capturedViewRep: NSBitmapImageRep?
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            contentView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) {
                contentView.cacheDisplay(in: contentView.bounds, to: rep)
                capturedViewRep = rep
            }
        }
        guard let viewRep = capturedViewRep else {
            throw Failure(description: "bitmapImageRepForCachingDisplay returned nil for \(url.lastPathComponent)")
        }

        guard let ctx = NSGraphicsContext(bitmapImageRep: canvasRep) else {
            throw Failure(description: "could not create graphics context")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let canvasRect = NSRect(origin: .zero, size: totalSize)
        let windowRect = NSRect(x: padding, y: padding, width: contentSize.width, height: contentSize.height)

        if padding > 0, let bgImage = backdrop.image(size: totalSize) {
            ctx.cgContext.draw(bgImage, in: canvasRect)

            // Draw soft glass shadow & frosted backdrop inside the rounded capsule.
            let path = NSBezierPath(roundedRect: windowRect, xRadius: cornerRadius, yRadius: cornerRadius)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(backdrop == .dark ? 0.50 : 0.24)
            shadow.shadowBlurRadius = 16
            shadow.shadowOffset = NSSize(width: 0, height: -5)
            shadow.set()
            (backdrop == .dark ? NSColor(white: 0.14, alpha: 0.72) : NSColor(white: 0.98, alpha: 0.72)).setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()

            if let blurred = blurredBackdrop(bgImage, radius: 10) {
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                ctx.cgContext.draw(blurred, in: canvasRect)
                (backdrop == .dark ? NSColor(white: 0.16, alpha: 0.78) : NSColor(white: 1.0, alpha: 0.80)).setFill()
                path.fill()
                NSGraphicsContext.restoreGraphicsState()
            }

            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            viewRep.draw(in: windowRect)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            (backdrop == .dark ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.125, alpha: 1) : NSColor(srgbRed: 0.965, green: 0.965, blue: 0.973, alpha: 1)).setFill()
            canvasRect.fill()
            viewRep.draw(in: windowRect)
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let png = canvasRep.representation(using: .png, properties: [:]) else {
            throw Failure(description: "png encoding failed")
        }
        try png.write(to: url)
    }

    private static func blurredBackdrop(_ image: CGImage, radius: Double) -> CGImage? {
        let ciImage = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ciImage.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: ciImage.extent)
    }

    // MARK: - Paste Stack

    private static func pasteStack(_ capsule: NSWindow, folder: URL?) async throws {
        guard let visible = NSScreen.screens.first?.visibleFrame else {
            throw Failure(description: "there is no screen for Paste Stack check")
        }

        // Isolate synthetic Paste Stack capture fixtures from user-configured Smart Rules strictly in memory
        // so UserDefaults.standard is never modified even if the debug run terminates early.
        SmartRuleService.shared.debugSuspendRuleEvaluation = true
        defer { SmartRuleService.shared.debugSuspendRuleEvaluation = false }

        // Anchor safely near lower-middle so upward growth from 40pt -> 280pt never hits the top edge.
        let baseAnchor = NSPoint(
            x: (visible.midX - PasteQueueHUDMetrics.width / 2).rounded(),
            y: (visible.minY + 120).rounded()
        )
        DeckUserDefaults.pasteQueueHUDPosition = baseAnchor
        DeckUserDefaults.pasteStackInterceptsCommandV = true
        DeckUserDefaults.pasteStackOrder = .oldestFirst
        queue.setOrder(.oldestFirst)
        DeckUserDefaults.queuePasteShortcut = KeyboardShortcut(
            modifiersRawValue: NSEvent.ModifierFlags([.control, .command]).rawValue,
            keyCode: UInt16(kVK_ANSI_V),
            displayKey: "V"
        )

        queue.closeQueue(style: .immediate)
        try await settle()

        // 1. Stale pre-open clipboard guard (NIT-04) & Ready empty state (316 x 40)
        let preOpenPasteboard = ClipboardService.shared.pasteboard
        preOpenPasteboard.clearContents()
        preOpenPasteboard.setString("Pre-open clipboard clip \(UUID().uuidString)", forType: .string)
        let preOpenChangeCount = preOpenPasteboard.changeCount
        expect(
            !PasteStackState<ClipboardItem>.shouldAcceptCapture(changeCount: preOpenChangeCount, minChangeCount: preOpenChangeCount),
            "Stale pre-open changeCount \(preOpenChangeCount) should not be accepted"
        )
        expect(
            PasteStackState<ClipboardItem>.shouldAcceptCapture(changeCount: preOpenChangeCount + 1, minChangeCount: preOpenChangeCount),
            "Fresh post-open changeCount \(preOpenChangeCount + 1) should be accepted"
        )

        queue.startPasteStackFromMenuBar()
        await ClipboardService.shared.checkForChanges()
        try await settle()
        expect(queue.isQueueMode && queue.isCollectingCopies, "Paste Stack did not enter collecting mode")
        expect(queue.entries.isEmpty, "Paste Stack opened non-empty from menu bar or swept stale pre-open clipboard")
        expect(capsule.isVisible, "Paste Stack Ready HUD is not visible")
        expect(
            PasteQueueHUDController.shared.capsuleFrame.size == CGSize(width: PasteQueueHUDMetrics.width, height: PasteQueueHUDMetrics.emptyReadyHeight),
            "Ready HUD size was \(PasteQueueHUDController.shared.capsuleFrame.size), expected \(PasteQueueHUDMetrics.width)x\(PasteQueueHUDMetrics.emptyReadyHeight)"
        )
        let anchoredOrigin = PasteQueueHUDController.shared.capsuleFrame.origin
        try await pictureBothAppearances(capsule, "hud-ready", folder)

        // 1d. Production ClipboardService capture path ingests a fresh post-open copy (CR-m17 / CR-R2-m1)
        let savedIgnoredApps = DeckUserDefaults.ignoredApps
        let savedSmartWindowTitle = DeckUserDefaults.smartWindowTitleDetection
        DeckUserDefaults.ignoredApps = []
        DeckUserDefaults.smartWindowTitleDetection = false
        defer {
            DeckUserDefaults.ignoredApps = savedIgnoredApps
            DeckUserDefaults.smartWindowTitleDetection = savedSmartWindowTitle
        }
        let liveCapturedText = "Live captured first clip \(UUID().uuidString)"
        preOpenPasteboard.clearContents()
        preOpenPasteboard.setString(liveCapturedText, forType: .string)
        await ClipboardService.shared.checkForChanges()
        try await settle()
        expect(
            queue.entries.count == 1 && queue.entries.first?.payload.listText == liveCapturedText,
            "Production ClipboardService.checkForChanges did not capture fresh post-open copy into Paste Stack"
        )
        queue.clearQueue(keepCollectingOpen: true)
        try await settle()

        // 1b. Empty Ready toast states (.skippedPrivate and .idleReminder) render inline at 316 x 40 (R1-SEC P1-9)
        queue.showFooterToast(.skippedPrivate)
        try await settle()
        let skippedText = NSLocalizedString("已跳过私密内容", comment: "Skipped private item toast")
        expect(
            PasteQueueHUDController.shared.capsuleFrame.size == CGSize(width: PasteQueueHUDMetrics.width, height: PasteQueueHUDMetrics.emptyReadyHeight),
            "Empty Ready skippedPrivate changed HUD size to \(PasteQueueHUDController.shared.capsuleFrame.size)"
        )
        expect(
            elements().contains { $0.text.contains(skippedText) },
            "Empty Ready HUD did not render .skippedPrivate toast"
        )

        queue.showFooterToast(.idleReminder)
        try await settle()
        let idleText = NSLocalizedString("空闲中 · 仍在收集", comment: "Idle reminder footer text")
        expect(
            PasteQueueHUDController.shared.capsuleFrame.size == CGSize(width: PasteQueueHUDMetrics.width, height: PasteQueueHUDMetrics.emptyReadyHeight),
            "Empty Ready idleReminder changed HUD size to \(PasteQueueHUDController.shared.capsuleFrame.size)"
        )
        expect(
            elements().contains { $0.text.contains(idleText) },
            "Empty Ready HUD did not render .idleReminder toast"
        )
        try await pictureBothAppearances(capsule, "hud-ready-idle", folder)
        queue.clearIdleReminderToastIfNeeded()
        PasteQueueHUDController.shared.update()
        try await settle()

        // 1c. Peek tooltip mirrors HUD sharingType (.readOnly -> .none) & purges plaintext on hide() (R1-ARCH P0-2 / R1-SEC P0-1)
        if let anchorView = capsule.contentView {
            let savedShare = DeckUserDefaults.showDuringScreenShare
            defer {
                DeckUserDefaults.showDuringScreenShare = savedShare
                PasteQueueHUDController.shared.configureWindowSharing()
            }
            let tooltipOwner = UUID()
            DeckUserDefaults.showDuringScreenShare = true
            PasteQueueHUDController.shared.configureWindowSharing()
            DeckPanelTooltipController.shared.show(
                text: "Shareable preview",
                placement: .top,
                ownerID: tooltipOwner,
                relativeTo: anchorView
            )
            expect(
                DeckPanelTooltipController.shared.debugPanelSharingType == .readOnly,
                "Tooltip panel did not mirror .readOnly sharingType when showDuringScreenShare is true"
            )
            DeckPanelTooltipController.hideIfInitialized(ownerID: tooltipOwner)

            DeckUserDefaults.showDuringScreenShare = false
            PasteQueueHUDController.shared.configureWindowSharing()
            DeckPanelTooltipController.shared.show(
                text: "Secret line 1\nSecret line 2",
                placement: .top,
                ownerID: tooltipOwner,
                relativeTo: anchorView
            )
            expect(
                DeckPanelTooltipController.shared.debugPanelSharingType == NSWindow.SharingType.none,
                "Tooltip panel did not mirror .none sharingType when showDuringScreenShare is false"
            )
            expect(
                DeckPanelTooltipController.shared.debugCurrentBubbleText == "Secret line 1\nSecret line 2",
                "Tooltip panel did not load expected multi-line preview text"
            )
            DeckPanelTooltipController.hideIfInitialized(ownerID: tooltipOwner)
            expect(
                DeckPanelTooltipController.shared.debugCurrentBubbleText == "",
                "Tooltip hide() did not purge plaintext from hostingView.rootView"
            )
        }

        // 2. Live item addition & deterministic upward growth: 40 -> 102 -> 136 -> 170 -> 204 -> 238 -> 272 -> 294 -> 294
        let sampleItems: [(item: ClipboardItem, ephemeral: Bool, expectedHeight: CGFloat)] = [
            (makeTextItem("Alex Rivera — Q4 Architecture Review"), false, 102),
            (makeImageItem(), true, 136),
            (makeURLItem("https://github.com/yuzeguitarist/Deck/issues/278"), false, 170),
            (makeColorItem("#FF9500"), false, 204),
            (makeCodeItem("func parseSnapshotPayload(_ snapshot: Snapshot) -> Payload?"), false, 238),
            (makeFileItem("/System/Applications/Notes.app"), false, 272),
            (makeTextItem("Shipping address line 2, One Apple Park Way, Cupertino"), false, 294),
            (makeTextItem("Invoice 2026-114 · Paid in full"), false, 294)
        ]

        for (index, sample) in sampleItems.enumerated() {
            queue.handlePasteStackCapture(
                PasteStackCaptureEvent(item: sample.item, isEphemeral: sample.ephemeral, changeCount: index + 1)
            )
            try await settle()
            expect(
                PasteQueueHUDController.shared.capsuleFrame.height == sample.expectedHeight,
                "after \(index + 1) item(s), HUD height was \(PasteQueueHUDController.shared.capsuleFrame.height), expected \(sample.expectedHeight)"
            )
            expect(
                PasteQueueHUDController.shared.capsuleFrame.origin == anchoredOrigin,
                "after \(index + 1) item(s), upward growth moved origin from \(anchoredOrigin) to \(PasteQueueHUDController.shared.capsuleFrame.origin)"
            )
            // A shadow of the system follows the shadow of the glass, with square corners.
            expect(!capsule.hasShadow, "after \(index + 1) item(s), the capsule has the system's shadow")
            let inset = PasteQueueHUDMetrics.shadowInset
            expect(
                capsule.frame == PasteQueueHUDController.shared.capsuleFrame.insetBy(dx: -inset, dy: -inset),
                "after \(index + 1) item(s), the window at \(capsule.frame) has no room for the shadow of \(PasteQueueHUDController.shared.capsuleFrame)"
            )
            if index == 0 {
                try await pictureBothAppearances(capsule, "hud-one", folder)
            } else if index == 3 {
                try await pictureBothAppearances(capsule, "hud-mixed", folder)
            }
        }

        // 3. Cmd+V interception, DeckPanel passthrough (NIT-01), autorepeat suppression, and Shift+Cmd+V passthrough
        let testPanel = DeckPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .borderless, backing: .buffered, defer: true)
        let testSettingsWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .titled, backing: .buffered, defer: true)
        expect(PasteQueueService.shouldPassThroughCommandVForDeckWindow(testPanel), "DeckPanel must pass through Cmd+V during Paste Stack")
        expect(PasteQueueService.shouldPassThroughCommandVForDeckWindow(testSettingsWindow), "Deck Settings window must pass through Cmd+V during Paste Stack")

        let layoutVKeyCode = Int(queue.cachedVKeyCode)
        let countBeforeRepeat = queue.remainingCount
        let repeatTaken = sendKeyEvent(code: layoutVKeyCode, flags: .maskCommand, isAutorepeat: true)
        try await settle()
        expect(repeatTaken, "Cmd+V autorepeat was not suppressed")
        expect(queue.remainingCount == countBeforeRepeat, "Cmd+V autorepeat popped an item unexpectedly")

        let shiftCmdVTaken = sendKeyEvent(code: layoutVKeyCode, flags: [.maskCommand, .maskShift], isAutorepeat: false)
        try await settle()
        expect(!shiftCmdVTaken, "Shift+Cmd+V should pass through when queue shortcut is Ctrl+Cmd+V")
        expect(queue.remainingCount == countBeforeRepeat, "Shift+Cmd+V popped an item unexpectedly")

        let cmdVTaken = sendKeyEvent(code: layoutVKeyCode, flags: .maskCommand, isAutorepeat: false)
        try await settle()
        expect(cmdVTaken, "Cmd+V was not intercepted during active Paste Stack")
        expect(queue.remainingCount == countBeforeRepeat - 1, "Cmd+V did not pop Row #1")
        expect(queue.canUndoLastPaste, "Undo was not enabled after pasting Row #1")

        // Add one more item so 8 scrollable items + Undo chip are visible together for visual inspection.
        queue.handlePasteStackCapture(
            PasteStackCaptureEvent(item: makeTextItem("Release checklist · macOS 26 Liquid Glass"), isEphemeral: false, changeCount: 99)
        )
        try await settle()
        try await pictureBothAppearances(capsule, "hud-scroll", folder)

        // 4. Undo last paste restores Row #1 and marks lastArrivalWasUndo (BUG-06)
        let countBeforeUndo = queue.remainingCount
        queue.undoLastPaste()
        try await settle()
        expect(queue.remainingCount == countBeforeUndo + 1, "Undo did not restore item count")
        expect(queue.lastArrivalWasUndo, "Undo did not mark lastArrivalWasUndo")
        expect(
            queue.entries.first?.payload.searchText == "Alex Rivera — Q4 Architecture Review",
            "Undo did not restore previous Row #1 to position 1"
        )
        expect(!queue.canUndoLastPaste, "Undo slot did not clear after restoring")

        // 5. Order toggle (Oldest <-> Newest) reverses entries
        let firstIDBeforeReverse = queue.entries.first?.id
        let lastIDBeforeReverse = queue.entries.last?.id
        queue.toggleOrder()
        try await settle()
        expect(queue.order == .newestFirst, "Order toggle did not switch to newestFirst")
        expect(queue.entries.first?.id == lastIDBeforeReverse && queue.entries.last?.id == firstIDBeforeReverse, "Order toggle did not reverse stack entries")
        queue.toggleOrder()
        try await settle()
        expect(queue.order == .oldestFirst, "Second order toggle did not restore oldestFirst")

        // 6. Plain-text toggle & Opt+Shift+Cmd+V rich-text stripping vs Cmd+V RTF preservation (CR-m18)
        queue.togglePlainText()
        expect(queue.forcePlainText, "Plain-text toggle did not enable forcePlainText")
        queue.togglePlainText()
        expect(!queue.forcePlainText, "Plain-text toggle did not disable forcePlainText")

        let savedSmartPurePaste = DeckUserDefaults.smartPurePaste
        DeckUserDefaults.smartPurePaste = false
        defer { DeckUserDefaults.smartPurePaste = savedSmartPurePaste }

        queue.clearQueue(keepCollectingOpen: true)
        try await settle()
        let plainRichText = "Formatted Deck Spec Plain"
        let richPreserveText = "Formatted Deck Spec Rich"
        queue.handlePasteStackCapture(
            PasteStackCaptureEvent(item: makeRichTextItem(plainRichText), isEphemeral: false, changeCount: 150)
        )
        queue.handlePasteStackCapture(
            PasteStackCaptureEvent(item: makeRichTextItem(richPreserveText), isEphemeral: false, changeCount: 151)
        )
        try await settle()

        let richPB = ClipboardService.shared.pasteboard
        let countBeforePlain = queue.remainingCount
        let beforeLimitedPaste = richPB.changeCount
        expect(queue.canPasteAllText, "limited access check needs two pasteable text entries")
        PasteQueueService.isolatedPermission = .limited
        guard let access = DiagnosticsUploadService.environment else { throw Failure(description: "missing build metadata") }
        let recorder = Diagnostics(file: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString),
                                   clientId: UUID(), environment: access)
        Diagnostics.current = recorder
        defer { Diagnostics.current = nil; recorder.close(discard: true) }
        let intercepted = sendKeyEvent(code: layoutVKeyCode, flags: .maskCommand, isAutorepeat: false)
        let queueIntercepted = sendKeyEvent(code: layoutVKeyCode, flags: [.maskCommand, .maskControl], isAutorepeat: false)
        expect(!intercepted && !queueIntercepted, "limited access swallowed a paste shortcut")
        queue.pasteNext()
        if let entry = queue.entries.last { queue.pasteEntry(id: entry.id) }
        queue.pasteAllTextItems()
        try await settle()
        expect(richPB.changeCount == beforeLimitedPaste, "limited access overwrote the clipboard without pasting")
        expect(queue.remainingCount == countBeforePlain && !queue.canUndoLastPaste, "limited access committed an undelivered paste")
        let preview = await recorder.preview() ?? ""
        let reports = try JSONDecoder().decode([DiagnosticsReport].self, from: Data(preview.utf8))
        let blocked = reports.flatMap(\.metrics).filter { $0.operation == .queuePaste && $0.outcome == .permissionDenied }
        expect(blocked.flatMap(\.bins).reduce(0, +) == 3, "missing or duplicated blocked Paste Stack actions")
        PasteQueueService.isolatedPermission = .granted

        let optShiftCmdVTaken = sendKeyEvent(code: layoutVKeyCode, flags: [.maskCommand, .maskAlternate, .maskShift], isAutorepeat: false)
        try await settle()
        expect(optShiftCmdVTaken, "Opt+Shift+Cmd+V was not intercepted during Paste Stack")
        expect(queue.remainingCount == countBeforePlain - 1, "Opt+Shift+Cmd+V did not pop Row #1")
        expect(richPB.string(forType: .string) == plainRichText, "Opt+Shift+Cmd+V did not write expected plain text")
        expect(richPB.data(forType: .rtf) == nil, "Opt+Shift+Cmd+V should strip RTF formatting when pasting as plain text")

        let richCmdVTaken = sendKeyEvent(code: layoutVKeyCode, flags: .maskCommand, isAutorepeat: false)
        try await settle()
        expect(richCmdVTaken, "Cmd+V was not intercepted on rich-text control fixture")
        expect(richPB.data(forType: .rtf) != nil, "Ordinary Cmd+V should preserve RTF formatting when smartPurePaste is off")

        // 7. Ephemeral item replay (recordInHistory: false + TransientType, zero DB writes)
        queue.closeQueue(style: .immediate)
        try await settle()
        queue.startPasteStackFromMenuBar()
        let ephemeralSecret = "Ephemeral Mimestream note \(UUID().uuidString)"
        queue.handlePasteStackCapture(
            PasteStackCaptureEvent(item: makeTextItem(ephemeralSecret), isEphemeral: true, changeCount: 200)
        )
        try await settle()

        let historyCountBefore = await DeckSQLManager.shared.count()
        let finalTaken = sendKeyEvent(code: layoutVKeyCode, flags: .maskCommand, isAutorepeat: false)
        try await settle()
        let historyCountAfter = await DeckSQLManager.shared.count()
        let pb = ClipboardService.shared.pasteboard
        let pastedString = pb.string(forType: .string)
        let hasTransientMarker = pb.types?.contains(ClipboardService.shared.transientPasteboardType) == true

        expect(finalTaken, "Final ephemeral item Cmd+V was not intercepted")
        expect(pastedString == ephemeralSecret, "Ephemeral replay did not write expected text to isolated pasteboard")
        expect(hasTransientMarker, "Ephemeral replay did not stamp org.nspasteboard.TransientType")
        expect(historyCountAfter == historyCountBefore, "Ephemeral replay leaked a record into history SQLite")
        expect(!queue.isQueueMode && !queue.isCollectingCopies, "Final paste did not disarm Paste Stack")

        // 8. Done confirmation state (316 x 40) visual render
        queue.isShowingDoneConfirmation = true
        PasteQueueHUDController.shared.showCompletionAndHide()
        try await settle()
        expect(
            PasteQueueHUDController.shared.capsuleFrame.size == CGSize(width: PasteQueueHUDMetrics.width, height: PasteQueueHUDMetrics.completedDoneHeight),
            "Done confirmation HUD size was \(PasteQueueHUDController.shared.capsuleFrame.size), expected \(PasteQueueHUDMetrics.width)x\(PasteQueueHUDMetrics.completedDoneHeight)"
        )
        try await pictureBothAppearances(capsule, "hud-done", folder)

        queue.closeQueue(style: .immediate)
        try await settle()

        // 9. Round-2 regression checks in PasteQueueCheck+Regressions.swift
        try await pasteStackRoundTwoRegressions(layoutVKeyCode: layoutVKeyCode)
    }

    static func sendKeyEvent(code: Int, flags: CGEventFlags, isAutorepeat: Bool) -> Bool {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true),
              let proxy = CGEventTapProxy(bitPattern: 1) else { return false }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isAutorepeat ? 1 : 0)
        let passed = PasteQueueService.handleEventTapCallback(
            proxy: proxy,
            type: .keyDown,
            event: event,
            refcon: Unmanaged.passUnretained(queue).toOpaque()
        )
        return passed == nil
    }

    static func makeTextItem(_ text: String) -> ClipboardItem {
        ClipboardItem(
            pasteboardType: .string,
            data: Data(text.utf8),
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "/System/Applications/Notes.app",
            appName: "Notes",
            searchText: text,
            contentLength: text.count,
            itemType: .text
        )
    }

    static func makeRichTextItem(_ text: String) -> ClipboardItem {
        let attributed = NSAttributedString(
            string: text,
            attributes: [.font: NSFont.boldSystemFont(ofSize: 14)]
        )
        let rtfData = (try? attributed.data(
            from: NSRange(location: 0, length: attributed.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )) ?? Data()
        return ClipboardItem(
            pasteboardType: .rtf,
            data: rtfData,
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "/System/Applications/TextEdit.app",
            appName: "TextEdit",
            searchText: text,
            contentLength: text.count,
            itemType: .richText
        )
    }

    static func makeURLItem(_ url: String) -> ClipboardItem {
        ClipboardItem(
            pasteboardType: .string,
            data: Data(url.utf8),
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "/Applications/Safari.app",
            appName: "Safari",
            searchText: url,
            contentLength: url.count,
            itemType: .url
        )
    }

    static func makeColorItem(_ hex: String) -> ClipboardItem {
        ClipboardItem(
            pasteboardType: .string,
            data: Data(hex.utf8),
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "",
            appName: "Digital Color Meter",
            searchText: hex,
            contentLength: hex.count,
            itemType: .color
        )
    }

    static func makeCodeItem(_ code: String) -> ClipboardItem {
        ClipboardItem(
            pasteboardType: .string,
            data: Data(code.utf8),
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "",
            appName: "Xcode",
            searchText: code,
            contentLength: code.count,
            itemType: .code
        )
    }

    static func makeFileItem(_ path: String) -> ClipboardItem {
        let data = Data(path.utf8)
        return ClipboardItem(
            pasteboardType: .fileURL,
            data: data,
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "/System/Library/CoreServices/Finder.app",
            appName: "Finder",
            searchText: path,
            contentLength: data.count,
            itemType: .file
        )
    }

    static func makeImageItem() -> ClipboardItem {
        let width = 160
        let height = 120
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        let pngData: Data
        if let rep, let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            let gradient = NSGradient(
                starting: NSColor(srgbRed: 0.98, green: 0.56, blue: 0.14, alpha: 1),
                ending: NSColor(srgbRed: 0.86, green: 0.27, blue: 0.16, alpha: 1)
            )
            gradient?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -35)
            NSColor.white.withAlphaComponent(0.30).setFill()
            NSBezierPath(ovalIn: NSRect(x: 24, y: 24, width: 72, height: 72)).fill()
            NSGraphicsContext.restoreGraphicsState()
            pngData = rep.representation(using: .png, properties: [:]) ?? Data()
        } else {
            pngData = Data()
        }
        return ClipboardItem(
            pasteboardType: .png,
            data: pngData,
            previewData: pngData,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "",
            appName: "Mimestream",
            searchText: "",
            contentLength: pngData.count,
            itemType: .image
        )
    }

    // MARK: - Place

    /// The first queue after a start of Deck shows the capsule where it was left.
    private static func opening(_ capsule: NSWindow) async throws {
        guard let visible = NSScreen.screens.last?.visibleFrame else { throw Failure(description: "there is no screen") }
        let place = NSPoint(x: visible.midX.rounded(), y: visible.midY.rounded())
        DeckUserDefaults.storage.set(Double(place.x), forKey: PrefKey.pasteQueueHUDPositionX.rawValue)
        DeckUserDefaults.storage.set(Double(place.y), forKey: PrefKey.pasteQueueHUDPositionY.rawValue)
        start(1)
        try await settle()
        expect(PasteQueueHUDController.shared.capsuleFrame.origin == place, "left at \(place), the capsule opens at \(PasteQueueHUDController.shared.capsuleFrame.origin)")
    }

    private static func dragging(_ capsule: NSWindow) async throws {
        DeckUserDefaults.queuePasteShortcut = .defaultQueuePaste
        start(9)
        try await settle()
        for (index, visible) in NSScreen.screens.map(\.visibleFrame).enumerated() {
            let place = NSPoint(x: visible.midX.rounded(), y: visible.midY.rounded())
            drag(capsule, to: place)
            try await settle()
            expect(PasteQueueHUDController.shared.capsuleFrame.origin == place, "dragged to \(place) on screen \(index), the capsule is at \(PasteQueueHUDController.shared.capsuleFrame.origin)")
            expect(
                PasteQueueHUDController.shared.debugPanelCursorModeDescription == "openHand",
                "after drag release on chrome, cursor mode was \(PasteQueueHUDController.shared.debugPanelCursorModeDescription) instead of openHand"
            )
            expect(!PasteQueueHUDController.shared.debugPanelIsDragging, "isDragging remained true after drag release")
            try await stays(capsule, "screen \(index)")

            for corner in [NSPoint(x: -9_000, y: -9_000), NSPoint(x: 9_000, y: 9_000)] {
                drag(capsule, to: corner)
                try await settle()
                expect(isOnScreen(), "dragged to \(corner), the capsule leaves the screen at \(PasteQueueHUDController.shared.capsuleFrame)")
                try await stays(capsule, "the edge")
            }
        }
    }

    /// Whatever the queue does, the capsule stays in its place, and the next queue finds it there.
    private static func stays(_ capsule: NSWindow, _ name: String) async throws {
        let origin = PasteQueueHUDController.shared.capsuleFrame.origin
        func expectPlace(_ event: String) async throws {
            try await settle()
            expect(capsule.isVisible && PasteQueueHUDController.shared.capsuleFrame.origin == origin, "on \(name), the capsule went from \(origin) to \(PasteQueueHUDController.shared.capsuleFrame.origin) after \(event)")
        }
        _ = press(kVK_ANSI_V)
        try await expectPlace("pasting")
        queue.addToQueue(AIChatPasteboard.clip("Another clip \(UUID())"))
        try await expectPlace("adding a clip")
        queue.toggleQueueMode()
        expect(!capsule.isVisible, "the capsule stays when the queue ends")
        expect(
            PasteQueueHUDController.shared.debugPanelCursorModeDescription == "arrow",
            "cursor mode was \(PasteQueueHUDController.shared.debugPanelCursorModeDescription) after HUD hid"
        )
        start(9)
        try await expectPlace("starting a new queue")
    }

    private static func isOnScreen() -> Bool {
        NSScreen.screens.contains { $0.visibleFrame.contains(PasteQueueHUDController.shared.capsuleFrame) }
    }

    /// Presses on the text of the capsule, moves the pointer until the corner would be at `place`, and lets go.
    private static func drag(_ capsule: NSWindow, to place: NSPoint) {
        let start = PasteQueueHUDController.shared.capsuleFrame.origin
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
