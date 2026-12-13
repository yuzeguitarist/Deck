// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Picture of the clipboard panel, the chat window or deckclip for isolated debug runs (DECK_MEMOPT_SCENARIO=panel-picture).
// Fills the isolated history with the clips of the scene file DECK_MEMOPT_FIXTURE, puts the app's
// own panel over the scene's backdrop and writes what the window server composites to the PNG file
// DECK_MEMOPT_OUTPUT. The window stays below the desktop picture and never takes focus. Scene
// files are written by scripts/press-kit/render.swift.

import AppKit
import ScreenCaptureKit

@available(macOS 26.0, *)
@MainActor
enum PanelPicture {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    struct Scene: Decodable {
        struct Clip: Decodable {
            /// Bundle identifier of the app it was copied from.
            var app: String
            var appName: String
            /// Seconds since it was copied.
            var age: Int64
            var text: String?
            var files: [String]?
        }

        var backdrop: String
        var width: CGFloat
        var height: CGFloat
        var dark: Bool
        /// Centers a panel that fits this many cards. Without it the panel sits at the bottom edge,
        /// as on a screen of the picture's size.
        var cards: Int?
        var search: String?
        /// The number of clips to queue, from the first.
        var queued: Int?
        /// Cards to click one after another, counted from the first card of the history, each once.
        var clicks: [Int]?
        /// A card to select and delete with the Delete key. The pictures are then taken at the moments in
        /// `film`, in seconds after the key, one file each: the output's name with the milliseconds added.
        var delete: Int?
        var film: [Double]?
        var clips: [Clip]
        /// Shows the chat window with this conversation instead of the panel.
        var chat: [ChatPicture.Turn]?
        /// Shows deckclip in a terminal with this conversation instead of the panel.
        var terminal: [ChatPicture.Turn]?
        /// Where that deckclip is.
        var deckclip: String?
    }

    /// Draws as the key window of the active app, which glass needs for its highlights.
    private final class StageWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc(hasKeyAppearance) var stageHasKeyAppearance: Bool { true }
        @objc(hasMainAppearance) var stageHasMainAppearance: Bool { true }
        @objc(_hasActiveAppearance) var stageHasActiveAppearance: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    static func run(manager: DeckSQLManager, scene path: String, output: String) async throws {
        let scene = try JSONDecoder().decode(Scene.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        guard let backdrop = NSImage(contentsOfFile: scene.backdrop) else {
            throw Failure(description: "backdrop missing: \(scene.backdrop)")
        }
        NSApp.setActivationPolicy(.accessory)

        for clip in scene.clips {
            let item = try makeItem(clip)
            guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
                throw Failure(description: "could not store the clip from \(clip.appName)")
            }
            if let url = item.url {
                // The card reads this cache, so no link is still loading in the picture.
                let metadata = await LinkMetadataService.shared.metadata(for: url, includeImage: false)
                guard metadata.title != nil, metadata.favicon != nil else {
                    throw Failure(description: "no title or icon for \(url.absoluteString); link cards need a network connection")
                }
            }
        }

        if let chat = scene.chat {
            return try await ChatPicture.run(chat, size: CGSize(width: scene.width, height: scene.height), isDark: scene.dark, over: backdrop, output: output)
        }

        if let terminal = scene.terminal, let deckclip = scene.deckclip {
            return try await TerminalPicture.run(deckclip, terminal, size: CGSize(width: scene.width, height: scene.height), over: backdrop, output: output)
        }

        let store = DeckDataStore.shared
        _ = try await MemOptBenchmark.openColdPanel(store: store)
        guard store.items.count == scene.clips.count else {
            throw Failure(description: "history shows \(store.items.count) of \(scene.clips.count) clips")
        }

        let controller = MainViewController()
        let window = makeStage(scene, backdrop: backdrop, panel: controller.view)
        MemOptIsolation.panelWindow = window
        controller.setPresented(true, animated: false)
        window.orderFrontRegardless()
        guard window.backingScaleFactor == 2 else {
            throw Failure(description: "the picture needs a Retina display as the main display")
        }
        try await Task.sleep(for: .milliseconds(500))

        if let search = scene.search {
            let viewModel = DeckViewModel.shared
            viewModel.focusArea = .search
            viewModel.query = search
            viewModel.onSearchChanged()
            guard await MemOptBenchmark.wait(5, { !viewModel.hasPendingSearch }), !store.items.isEmpty else {
                throw Failure(description: "no results for \(search)")
            }
        }
        if let queued = scene.queued {
            let queue = PasteQueueService.shared
            queue.toggleQueueMode()
            for item in store.items.prefix(queued) {
                queue.addToQueue(item)
            }
            PasteQueueHUDController.shared.hide()
        }

        if let clicks = scene.clicks {
            guard Set(clicks).count == clicks.count else {
                throw Failure(description: "scene clicks must name distinct cards")
            }
            for card in clicks {
                try await click(card: card, in: window)
            }
        }

        // Thumbnails, Markdown and calculations arrive shortly after the cards.
        try await Task.sleep(for: .seconds(3))
        if let card = scene.delete {
            try await click(card: card, in: window)
            try pressDelete(in: window)
            let start = ContinuousClock.now
            for moment in scene.film ?? [1] {
                try await Task.sleep(until: start + .milliseconds(Int(moment * 1000)), clock: .continuous)
                let name = String(format: "%@-%04d.png", (output as NSString).deletingPathExtension, Int(moment * 1000))
                try await capture(window, to: URL(fileURLWithPath: name))
            }
        } else {
            try await capture(window, to: URL(fileURLWithPath: output))
        }
        window.orderOut(nil)
    }

    /// Presses the Delete key in the panel, as the keyboard would.
    private static func pressDelete(in window: NSWindow) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}",
                isARepeat: false, keyCode: KeyCode.delete
            ) else { throw Failure(description: "no key event") }
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// Clicks the middle of a card through the window, as the pointer would, and waits until a second click
    /// could no longer make a double click and the history has scrolled to the card.
    private static func click(card: Int, in window: NSWindow) async throws {
        guard let history = historyScrollView(in: window.contentView) else {
            throw Failure(description: "the panel has no history to click")
        }
        let pitch = DeckViewModel.shared.horizontalCardSize + Const.cardSpace
        let cardLeft = Const.cardSpace + CGFloat(card) * pitch
        let cardRight = cardLeft + DeckViewModel.shared.horizontalCardSize
        var bounds = history.contentView.bounds
        // Scroll the requested card into view if it lies outside the visible viewport.
        if cardLeft < bounds.minX || cardRight > bounds.maxX {
            let maxOriginX = max(0, (history.documentView?.frame.width ?? 0) - bounds.width)
            let targetX = min(max(0, cardLeft - Const.cardSpace), maxOriginX)
            history.contentView.scroll(to: NSPoint(x: targetX, y: bounds.minY))
            history.reflectScrolledClipView(history.contentView)
            try await Task.sleep(for: .milliseconds(100))
            bounds = history.contentView.bounds
        }
        // A card cut off by the edge is clicked where it shows.
        let middle = NSPoint(
            x: min(max(cardLeft + DeckViewModel.shared.horizontalCardSize / 2 - bounds.minX, 24), history.bounds.maxX - 24),
            y: history.bounds.midY
        )
        let location = history.convert(middle, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ) else { throw Failure(description: "no mouse event") }
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(60))
        }
        try await Task.sleep(for: .seconds(1))
    }

    /// The scroll view of the horizontal history, in the stack or the strip: the one that bounces sideways only.
    private static func historyScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scrollView = view as? NSScrollView, scrollView.horizontalScrollElasticity == .allowed,
           scrollView.verticalScrollElasticity == .none {
            return scrollView
        }
        for subview in view.subviews {
            if let found = historyScrollView(in: subview) { return found }
        }
        return nil
    }

    /// Parses the clip as a copy from its app.
    private static func makeItem(_ clip: Scene.Clip) throws -> ClipboardItem {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: clip.app) else {
            throw Failure(description: "app missing: \(clip.app)")
        }
        let type = clip.files == nil ? PasteboardType.string.rawValue : PasteboardType.fileURL.rawValue
        let snapshot = ClipboardItem.PasteboardSnapshot(
            items: [.init(
                types: [type],
                dataByType: clip.text.map { [type: Data($0.utf8)] } ?? [:],
                stringByType: clip.text.map { [type: $0] } ?? [:]
            )],
            fileURLPaths: clip.files ?? [],
            fallbackImageData: nil,
            timestamp: Int64(Date().timeIntervalSince1970) - clip.age,
            // Safari is a link in /Applications, and a link's icon has a badge.
            appPath: app.resolvingSymlinksInPath().path,
            appName: clip.appName,
            changeCount: 0
        )
        guard let item = ClipboardItem(snapshot: snapshot) else {
            throw Failure(description: "the clip from \(clip.appName) has no content")
        }
        return item
    }

    private static func makeStage(_ scene: Scene, backdrop: NSImage, panel: NSView) -> NSWindow {
        let frame = NSRect(x: 0, y: 0, width: scene.width, height: scene.height)
        let window = StageWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.appearance = NSAppearance(named: scene.dark ? .darkAqua : .aqua)
        window.colorSpace = .sRGB

        let picture = NSImageView(frame: frame)
        picture.image = backdrop
        picture.imageScaling = .scaleAxesIndependently
        let content = NSView(frame: frame)
        content.wantsLayer = true
        content.addSubview(picture)
        content.addSubview(panel)
        panel.frame = panelFrame(scene)
        window.contentView = content
        return window
    }

    private static func panelFrame(_ scene: Scene) -> NSRect {
        let height = DeckViewModel.shared.horizontalPanelHeight
        guard let cards = scene.cards else {
            let inset = Const.verticalWindowInset
            return NSRect(x: inset, y: inset, width: scene.width - inset * 2, height: height)
        }
        let width = CGFloat(cards) * (DeckViewModel.shared.horizontalCardSize + Const.cardSpace) + Const.cardSpace
        return NSRect(x: (scene.width - width) / 2, y: (scene.height - height) / 2, width: width, height: height)
    }

    /// The app may capture its own windows without the screen recording permission.
    private static func capture(_ window: NSWindow, to url: URL) async throws {
        let windows = try await SCShareableContent.currentProcess.windows
        guard let shared = windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw Failure(description: "the window server does not list the picture's window")
        }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * window.backingScaleFactor)
        configuration.height = Int(window.frame.height * window.backingScaleFactor)
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.captureResolution = .best
        configuration.ignoreShadowsSingleWindow = true
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: shared), configuration: configuration
        )
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw Failure(description: "png encoding failed")
        }
        try data.write(to: url)
    }
}
#endif
