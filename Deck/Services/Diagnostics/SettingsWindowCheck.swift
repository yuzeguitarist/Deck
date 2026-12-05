// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Settings check for isolated debug runs (DECK_MEMOPT_SCENARIO=settings).
// Opens the real settings window, visits every page and opens every menu on it, and fails
// when a menu leaves the area it has to stay in. With DECK_MEMOPT_OUTPUT set to a folder it
// also writes a picture of each page and each open menu there. Pages write files under the
// home folder, so the run needs CFFIXED_USER_HOME set to a folder of its own; the preferences
// they save are put back when the run ends.

import AppKit
import Darwin
import SwiftUI

@MainActor
enum SettingsWindowCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func run(output: String) async throws {
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], !home.isEmpty else {
            throw Failure(description: "set CFFIXED_USER_HOME to an empty folder; settings pages write files under the home folder")
        }
        // CFFIXED_USER_HOME does not move preferences, so they are restored instead.
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer { restorePreferences(savedPreferences, domain: domain) }

        NSApp.setActivationPolicy(.regular)
        let controller = SettingsWindowController.shared
        controller.window?.animationBehavior = .none
        controller.showWindow()
        NSApp.activate(ignoringOtherApps: true)
        controller.window?.makeKeyAndOrderFront(nil)
        guard let window = controller.window else { throw Failure(description: "settings window missing") }
        let folder = output.isEmpty ? nil : URL(fileURLWithPath: output, isDirectory: true)
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        try await settle(milliseconds: 1200)
        let navigation = SettingsNavigationState.shared
        var pages: [(String, () -> Void)] = SettingsTab.allCases.map { tab in
            (tab.rawValue, { navigation.open(tab) })
        }
        pages.append(("smart-rule-editor", {
            navigation.open(.smartRules)
            navigation.push(.smartRule(nil))
        }))
        pages.append(("plugin-guide", {
            navigation.open(.scriptPlugins)
            navigation.push(.pluginGuide)
        }))
        let templates = TemplateLibraryService.shared
        let library = templates.libraries.first ?? templates.createLibrary(name: "Replies")
        if templates.getItemCount(for: library) == 0 {
            templates.addTextItem("Thanks, I will get back to you soon.", to: library)
            templates.addTextItem("https://example.com/docs", to: library)
        }
        pages.append(("template-library", {
            navigation.open(.templateLibrary)
            navigation.push(.templateLibrary(library.id))
        }))

        var menuCount = 0
        for (index, page) in pages.enumerated() {
            page.1()
            try await settle(milliseconds: 900)
            let name = String(format: "%02d-%@", index, page.0)
            try checkFits(window, page: name)
            if let folder {
                try captureScrolling(window, into: folder, name: name)
            }
            menuCount += try await checkMenus(on: window, page: name, folder: folder)
        }
        print("SETTINGS_PAGES \(pages.count) MENUS \(menuCount)")
        window.close()
        if let folder {
            try await captureUpdateWindow(to: folder.appendingPathComponent(String(format: "%02d-update.png", pages.count)))
        }
    }

    /// Puts the app's preferences back as they were before the run.
    private static func restorePreferences(_ saved: [String: Any]?, domain: String) {
        if let saved {
            UserDefaults.standard.setPersistentDomain(saved, forName: domain)
        } else {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        CFPreferencesAppSynchronize(domain as CFString)
    }

    /// The window that offers a new version, filled with a sample release.
    private static func captureUpdateWindow(to url: URL) async throws {
        let sample = UpdateInfo(
            version: SemVer(9, 9, 9),
            tag: "v9.9.9",
            releasePageURL: URL(string: "https://example.com")!,
            downloadURL: URL(string: "https://example.com")!,
            releaseNotes: "## Improvements\n\n- First change\n- Second change\n\n## Fixes\n\n- A fix",
            publishedAt: nil,
            assetName: "Deck.dmg",
            assetSHA256: String(repeating: "0", count: 64),
            assetSize: nil,
            assetVersionTag: "9.9.9"
        )
        let controller = UpdatePromptWindowController.shared
        controller.window?.animationBehavior = .none
        controller.show(update: sample)
        try await settle(milliseconds: 600)
        if let window = controller.window {
            try capture(window, to: url)
        }
        controller.closeWindow()
    }

    /// Scrolls through the page and opens every menu button as it comes into view,
    /// checking where each menu went.
    private static func checkMenus(on window: NSWindow, page: String, folder: URL?) async throws -> Int {
        guard let host = SettingsMenuHostState.debugCurrent else { return 0 }
        var checked = Set<UUID>()
        for fraction in stride(from: 0.0, through: 1.0, by: 0.2) {
            scrollDetail(of: window, toFraction: fraction)
            try await settle(milliseconds: 250)
            let visible = CGRect(origin: .zero, size: host.debugSize)
            let triggers = host.debugTriggers
                .filter { !checked.contains($0.key) && visible.contains($0.value.frame) }
                .sorted { ($0.value.frame.minY, $0.value.frame.minX) < ($1.value.frame.minY, $1.value.frame.minX) }
            for (owner, trigger) in triggers {
                checked.insert(owner)
                trigger.open()
                try await settle(milliseconds: 120)
                guard host.presentation != nil else { continue }
                guard let frame = host.placedFrame, let bounds = host.placementBounds else {
                    throw Failure(description: "\(page): menu \(checked.count) was not placed")
                }
                let tolerance: CGFloat = 0.5
                guard frame.width > 0, frame.height > 0,
                      frame.minX >= bounds.minX - tolerance, frame.maxX <= bounds.maxX + tolerance,
                      frame.minY >= bounds.minY - tolerance, frame.maxY <= bounds.maxY + tolerance,
                      visible.contains(bounds) else {
                    throw Failure(description: "\(page): menu \(checked.count) at \(frame) leaves \(bounds)")
                }
                if let folder {
                    try capture(window, to: folder.appendingPathComponent("\(page)-menu-\(checked.count).png"))
                    // A list that scrolls is pictured again partway down, its rows passing under the search field.
                    if let list = menuScrollView(in: window, width: frame.width), let document = list.documentView,
                       document.frame.height > list.contentView.bounds.height + 1 {
                        setScroll(list, document: document, y: 60)
                        try await settle(milliseconds: 200)
                        try capture(window, to: folder.appendingPathComponent("\(page)-menu-\(checked.count)-scrolled.png"))
                    }
                }
                host.dismiss()
                try await settle(milliseconds: 60)
            }
        }
        scrollDetail(of: window, toFraction: 0)
        return checked.count
    }

    /// A page wider than its column spills under the sidebar and out of the window.
    private static func checkFits(_ window: NSWindow, page: String) throws {
        guard let scrollView = detailScrollView(in: window), let root = window.contentView else {
            throw Failure(description: "\(page): page scroll view not found")
        }
        let frame = scrollView.convert(scrollView.bounds, to: nil)
        guard frame.minX >= SettingsMetrics.sidebarWidth - 1, frame.maxX <= root.bounds.maxX + 0.5 else {
            throw Failure(description: "\(page): page at \(frame) does not fit its column")
        }
    }

    private static func settle(milliseconds: Int) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    // MARK: - Pictures

    private static func captureScrolling(_ window: NSWindow, into folder: URL, name: String) throws {
        guard let scrollView = detailScrollView(in: window), let document = scrollView.documentView else {
            try capture(window, to: folder.appendingPathComponent("\(name).png"))
            return
        }
        let visible = scrollView.contentView.bounds.height
        let top = -scrollView.contentInsets.top
        let bottom = max(top, document.frame.height - visible)
        print("SETTINGS_SCROLL \(name) document \(document.frame.height) visible \(visible) inset \(scrollView.contentInsets.top)")
        var y = top
        var part = 0
        while true {
            setScroll(scrollView, document: document, y: min(y, bottom))
            window.displayIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            try capture(window, to: folder.appendingPathComponent("\(name)-\(part).png"))
            part += 1
            guard y < bottom, part < 10 else { break }
            y += visible * 0.8
        }
        setScroll(scrollView, document: document, y: top)
    }

    private static func scrollDetail(of window: NSWindow, toFraction fraction: CGFloat) {
        guard let scrollView = detailScrollView(in: window), let document = scrollView.documentView else { return }
        let top = -scrollView.contentInsets.top
        let bottom = max(top, document.frame.height - scrollView.contentView.bounds.height)
        setScroll(scrollView, document: document, y: top + (bottom - top) * fraction)
    }

    /// Scrolls so that `y`, measured from the top of the content, is at the top of the view.
    private static func setScroll(_ scrollView: NSScrollView, document: NSView, y: CGFloat) {
        let flippedY = document.isFlipped ? y : document.frame.height - scrollView.contentView.bounds.height - y
        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: flippedY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// The page: of the scroll views reaching past the sidebar, the one with the tallest content.
    private static func detailScrollView(in window: NSWindow) -> NSScrollView? {
        guard let root = window.contentView else { return nil }
        var found: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scrollView = view as? NSScrollView,
               scrollView.convert(scrollView.bounds, to: nil).maxX > SettingsMetrics.sidebarWidth + 1 {
                found.append(scrollView)
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    /// The list of the open menu: the smallest scroll view as wide as the menu.
    private static func menuScrollView(in window: NSWindow, width: CGFloat) -> NSScrollView? {
        guard let root = window.contentView else { return nil }
        var found: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scrollView = view as? NSScrollView,
               abs(scrollView.convert(scrollView.bounds, to: nil).width - width) <= 2 {
                found.append(scrollView)
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return found.min { $0.frame.height < $1.frame.height }
    }

    /// A picture of one of this app's own windows, as the window server composites it.
    private static func capture(_ window: NSWindow, to url: URL) throws {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") else {
            throw Failure(description: "window capture unavailable")
        }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        // Include this window only; ignore its frame shadow; best resolution.
        guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), (1 << 0) | (1 << 3))?.takeRetainedValue() else {
            throw Failure(description: "window capture failed")
        }
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw Failure(description: "png encoding failed")
        }
        try data.write(to: url)
    }
}
#endif
