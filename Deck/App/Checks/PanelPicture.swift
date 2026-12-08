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
            store.items.prefix(queued).forEach(queue.addToQueue)
            PasteQueueHUDController.shared.hide()
        }

        // Thumbnails, Markdown and calculations arrive shortly after the cards.
        try await Task.sleep(for: .seconds(3))
        try await capture(window, to: URL(fileURLWithPath: output))
        window.orderOut(nil)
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
