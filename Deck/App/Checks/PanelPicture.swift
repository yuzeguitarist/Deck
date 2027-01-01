// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Picture of the clipboard panel, the chat window or deckclip for isolated debug runs (DECK_MEMOPT_SCENARIO=panel-picture).
// Fills the isolated history with the clips of the scene file DECK_MEMOPT_FIXTURE, puts the app's
// own panel over the scene's backdrop and writes what the window server composites to the PNG file
// DECK_MEMOPT_OUTPUT. The window stays below the desktop picture and never takes focus. Scene
// files are written by scripts/press-kit/render.swift.

import AppKit
import PDFKit
import ScreenCaptureKit
import SwiftUI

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
            /// A PNG file whose picture was copied, as from a browser.
            var image: String?
        }

        var backdrop: String
        var width: CGFloat
        var height: CGFloat
        var dark: Bool
        /// Centers a panel that fits this many cards. Without it the panel sits at the bottom edge,
        /// as on a screen of the picture's size.
        var cards: Int?
        var search: String?
        /// Puts the insertion point behind this many characters of the search.
        var caret: Int?
        /// Writes into the search field: "/date:" chooses that rule from the list, "<moveLeft:>" does what the
        /// key for that command does, "@90" clicks 90 points behind the start of the field, "@@90" twice,
        /// "~ni" is an input method that has not decided yet, "^ni" is pasted, and anything else is typed. Text and selection after each step are printed.
        /// The picture is taken right after it, while the insertion point is on.
        var typing: [String]?
        /// The number of clips to queue, from the first.
        var queued: Int?
        /// Cards to click one after another, counted from the first card of the history, each once.
        var clicks: [Int]?
        /// A card to select and delete with the Delete key. The pictures are then taken at the moments in
        /// `film`, in seconds after the key, one file each: the output's name with the milliseconds added.
        var delete: Int?
        var film: [Double]?
        /// "newTag" opens the field of a new tag, "image", "text" or "lastTag" chooses that tag, "menu" opens the menu of
        /// `card`, "submenu" also a submenu in it, the first or that of number `place`, "preview" the preview of `card`, "scroll" also scrolls it
        /// by `place` points down and to the right, a PDF at twice its size, and "flip" goes
        /// quickly through the previews of all pictures. "refuseKey" opens the panel of an encrypted history without
        /// access to its key. "numbers" holds the key that shows the numbers of the cards, "selectAll" then also
        /// presses A, "queue" starts the queue, "file" clicks at
        /// `place` in the row of files of the preview, "update" shows the update window, "code" a QR code and "phone" the one for the iPhone app. The pictures
        /// are then taken at the moments in `film`, in seconds after it.
        var action: String?
        var card: Int?
        var place: CGFloat?
        /// Scrolls the vertical history down by this many points before the action.
        var scrolled: CGFloat?
        /// Films the window from half a second before the action until this many seconds after it began, instead
        /// of the moments in `film`. Menus and previews have windows of their own and are not in it; "flip"
        /// films the preview instead. The names of the frames have their milliseconds, counted from the first.
        var burst: Double?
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
        private lazy var panelFieldEditor = PanelFieldEditor.makePanelEditor()
        override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
            PanelFieldEditor.serves(object) ? panelFieldEditor : super.fieldEditor(createFlag, for: object)
        }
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

        let isKeyRefused = scene.action == "refuseKey"
        if isKeyRefused {
            MemOptIsolation.isProtected = true
            guard await MemOptBenchmark.setEncryption(true, manager: manager) else { throw Failure(description: "the history was not encrypted") }
            SecurityService.shared.resetAuthentication()
            (IsolatedKeychain["history.own"], IsolatedKeychain["history.is-ours"]) = (nil, nil)
            IsolatedKeychain.setPerson { false }
        }
        let store = DeckDataStore.shared
        if isKeyRefused {
            store.prepareInitialData(commitWhenReady: true)
            store.setPanelActive(true)
            guard await MemOptBenchmark.wait(5, { SecurityService.shared.needsAccess && !store.isPreparingInitialPresentation }) else {
                throw Failure(description: "the panel does not tell of the missing access")
            }
        } else {
            _ = try await MemOptBenchmark.openColdPanel(store: store)
        }
        guard store.items.count == (isKeyRefused ? 0 : scene.clips.count) else {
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
            guard await MemOptBenchmark.wait(5, { !viewModel.hasPendingSearch }), (!store.items.isEmpty || scene.search?.contains("\u{2063}") == true) else {
                throw Failure(description: "no results for \(search)")
            }
        }
        if let typing = scene.typing {
            let viewModel = DeckViewModel.shared
            viewModel.focusArea = .search
            try await Task.sleep(for: .milliseconds(700))
            for text in typing {
                guard let editor = searchField(in: window.contentView)?.currentEditor() as? NSTextView else {
                    throw Failure(description: "the search field does not have the keyboard")
                }
                if text.hasPrefix("/"), let kind = SearchRuleKind.allCases.first(where: { $0.tokenText == text.dropFirst() }) {
                    viewModel.presentRulePicker(insertionIndex: editor.selectedRange().location)
                    viewModel.activateRule(kind)
                } else if text.hasPrefix("~") {
                    let letters = String(text.dropFirst())
                    let marked = NSAttributedString(string: letters, attributes: [
                        .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: NSColor.controlAccentColor, .markedClauseSegment: 0,
                    ])
                    editor.setMarkedText(marked, selectedRange: NSRange(location: marked.length, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                } else if text.hasPrefix("^") {
                    let pasteboard = NSPasteboard.withUniqueName()
                    pasteboard.clearContents()
                    pasteboard.setString(String(text.dropFirst()), forType: .string)
                    _ = editor.readSelection(from: pasteboard)
                    pasteboard.releaseGlobally()
                } else if text.hasPrefix("@"), let x = Double(text.drop { $0 == "@" }) {
                    let place = editor.convert(NSPoint(x: x, y: editor.bounds.midY), to: nil)
                    for count in 1...(text.hasPrefix("@@") ? 2 : 1) {
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            if let event = NSEvent.mouseEvent(
                                with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1
                            ) { NSApp.postEvent(event, atStart: false) }
                        }
                    }
                } else if text.hasPrefix("<") {
                    editor.doCommand(by: NSSelectorFromString(String(text.dropFirst().dropLast())))
                } else {
                    editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
                }
                try await Task.sleep(for: .milliseconds(350))
                let place = editor.selectedRange()
                let written = editor.string.replacingOccurrences(of: String(SearchRuleToken.marker), with: "*")
                print("SEARCH_FIELD \(text) -> [\(written)] \(place.location)+\(place.length) query [\(viewModel.query == editor.string ? "same" : viewModel.query)]")
            }
            if let caret = scene.caret, let editor = searchField(in: window.contentView)?.currentEditor() as? NSTextView {
                editor.setSelectedRange(NSRange(location: caret, length: 0))
            }
            // The insertion point is off half of the time.
            for part in 0..<4 {
                let name = String(format: "%@-%d.png", (output as NSString).deletingPathExtension, part)
                try await capture(window, to: URL(fileURLWithPath: name))
                try await Task.sleep(for: .milliseconds(180))
            }
            window.orderOut(nil)
            return
        }
        if let caret = scene.caret {
            guard let field = searchField(in: window.contentView), window.makeFirstResponder(field), let editor = field.currentEditor() else {
                throw Failure(description: "the search field does not take the keyboard")
            }
            editor.selectedRange = NSRange(location: caret, length: 0)
            editor.scrollRangeToVisible(editor.selectedRange)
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

        if let scrolled = scene.scrolled {
            guard let history = verticalHistory(in: window.contentView)?.scrollView else { throw Failure(description: "no vertical history to scroll") }
            history.contentView.scroll(to: history.contentView.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: scrolled), size: history.contentView.bounds.size)).origin)
            history.reflectScrolledClipView(history.contentView)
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
        } else if let action = scene.action {
            var filmed = window
            let pictures = store.items.filter { $0.itemType == .image }
            if action == "flip" {
                MainWindowController.shared.preview.show(item: pictures[0], relativeTo: window)
                MainWindowController.shared.preview.syncAppearance(window.appearance)
                filmed = NSApp.windows.first { $0.isVisible && $0 is ClearGlassPanel } ?? window
            }
            let film = scene.burst == nil ? nil : try await startFilm(of: filmed)
            let viewModel = DeckViewModel.shared
            switch action {
            case "refuseKey": break
            case "numbers": try holdQuickPasteKey(in: window)
            case "selectAll":
                try holdQuickPasteKey(in: window)
                try await Task.sleep(for: .milliseconds(500))
                try pressSelectAll(in: window)
            case "queue": PasteQueueService.shared.toggleQueueMode()
            case "file":
                MainWindowController.shared.preview.show(item: store.items[scene.card ?? 0], relativeTo: window)
                MainWindowController.shared.preview.syncAppearance(window.appearance)
                try await Task.sleep(for: .milliseconds(800))
                guard let preview = NSApp.windows.first(where: { $0.isVisible && $0 is ClearGlassPanel }) else { throw Failure(description: "no preview") }
                // Beside the letters of the third name: the whole capsule has to take the click.
                try await click(at: NSPoint(x: scene.place ?? 480, y: preview.frame.height - 40), in: preview)
            case "update": show(UpdatePromptView(updateService: .shared, update: sampleUpdate, onDismiss: {}), in: window)
            case "phone": show(PhoneAppCodeView(onClose: {}).background(SettingsColors.background), in: window)
            case "code":
                let model = QRCodeViewModel()
                model.update(url: URL(string: "https://deckclip.app/plugins")!)
                show(QRCodeOverlayContent(viewModel: model, onDismiss: {}), in: window)
            case "newTag": viewModel.startCreatingTag()
            case "saveTag":
                viewModel.startCreatingTag()
                try await Task.sleep(for: .milliseconds(700))
                viewModel.commitNewTag()
            case "tagMenu":
                viewModel.addTag(name: "Work", color: DeckTag.colorPalette[3])
                try await Task.sleep(for: .milliseconds(500))
                let chip = TagChipView(tag: viewModel.tags[viewModel.tags.count - 1], isSelected: false, scrollEdges: .clear)
                PanelMenu.shared.open(chip.menuEntries(), at: NSPoint(x: 440, y: 280), in: window)
            case "text", "image": viewModel.tags.first { $0.id == (action == "text" ? 2 : 3) }.map(viewModel.selectTag)
            case "lastTag": viewModel.tags.last.map(viewModel.selectTag)
            case "menu", "submenu":
                PanelMenu.shared.open(
                    ClipItemMenu.entries(for: .init(
                        item: store.items[scene.card ?? 0], isMultiSelected: false, onStartTitleEditing: {}, onTogglePreview: {}, onDelete: {}
                    )),
                    at: NSPoint(x: 340 + CGFloat(scene.card ?? 0) * 230, y: 150), in: window
                )
                if action == "submenu", let menu = AIChatMenu.last?.levels.first?.model {
                    try await Task.sleep(for: .milliseconds(200))
                    menu.entries.indices.filter { menu.entries[$0].submenu != nil }[safe: Int(scene.place ?? 0)].map(menu.choose)
                }
            case "flip":
                // Faster than the keyboard repeats.
                for index in 0..<12 {
                    MainWindowController.shared.preview.show(item: pictures[index % pictures.count], relativeTo: window)
                    try await Task.sleep(for: .milliseconds(50))
                }
            case "preview", "scroll":
                MainWindowController.shared.preview.show(item: store.items[scene.card ?? 0], relativeTo: window)
                MainWindowController.shared.preview.syncAppearance(window.appearance)
                guard action == "scroll" else { break }
                try await Task.sleep(for: .seconds(1))
                guard let content = NSApp.windows.first(where: { $0.isVisible && $0 is ClearGlassPanel })?.contentView,
                      let scroll = PanelCheck.scrollView(in: content) else { throw Failure(description: "nothing to scroll in the preview") }
                (scroll.superview as? PDFView)?.scaleFactor *= 2
                var place = scroll.contentView.bounds.origin
                place.x += scene.place ?? 0
                place.y += (scroll.contentView.isFlipped ? 1 : -1) * (scene.place ?? 0)
                scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(NSRect(origin: place, size: scroll.contentView.bounds.size)).origin)
                scroll.reflectScrolledClipView(scroll.contentView)
                scroll.flashScrollers()
            default: throw Failure(description: "no action named \(action)")
            }
            let start = ContinuousClock.now
            if let film, let burst = scene.burst {
                try await Task.sleep(for: .seconds(burst))
                try await film.stream.stopCapture()
                let frames = film.frames.queue.sync { film.frames.images }
                for (time, image) in frames {
                    let name = String(format: "%@-%04d.png", (output as NSString).deletingPathExtension, Int((time - (frames.first?.0 ?? 0)) * 1000))
                    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: name))
                }
            }
            for moment in scene.burst == nil ? scene.film ?? [1] : [] {
                try await Task.sleep(until: start + .milliseconds(Int(moment * 1000)), clock: .continuous)
                let name = String(format: "%@-%04d.png", (output as NSString).deletingPathExtension, Int(moment * 1000))
                try await capture(window, to: URL(fileURLWithPath: name))
            }
        } else {
            try await capture(window, to: URL(fileURLWithPath: output))
        }
        window.orderOut(nil)
    }

    private static func startFilm(of window: NSWindow) async throws -> (stream: SCStream, frames: AIChatWindowCheck.Frames) {
        guard let shared = try await SCShareableContent.currentProcess.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw Failure(description: "the window server does not list the picture's window")
        }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width)
        configuration.height = Int(window.frame.height)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.queueDepth = 8
        configuration.showsCursor = false
        configuration.colorSpaceName = CGColorSpace.sRGB
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: shared), configuration: configuration, delegate: nil)
        let frames = AIChatWindowCheck.Frames()
        try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: frames.queue)
        try await stream.startCapture()
        try await Task.sleep(for: .milliseconds(500))
        return (stream, frames)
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

    private static func pressSelectAll(in window: NSWindow) throws {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a",
            isARepeat: false, keyCode: KeyCode.a
        ) else { throw Failure(description: "no key event") }
        NSApp.postEvent(event, atStart: false)
    }

    private static func show(_ view: some View, in window: NSWindow) {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: window.frame.size)
        window.contentView?.addSubview(host)
    }

    private static var sampleUpdate: UpdateInfo {
        let notes = """
        # Cōnfluēns

        ### 新增

        - **iCloud 同步与附近设备同步** \u{20}
          在“设置 › 同步”中，可通过端到端加密的 iCloud 或不联网的局域网在多台设备间同步剪贴板历史和标签。
        - **面板多选、原地编辑与固定面板**（#130 #190） \u{20}
          支持用 `⌘/⇧` 点击、⇧+方向键或 ⌘A 多选条目，回车批量粘贴。

        ---

        ### 改进

        - **更低内存占用** \u{20}
          横版历史条按可见区域复用卡片视图，大图缩略图加密缓存到磁盘。
        - **安全加固** \u{20}
          自动更新安装前新增发布签名与代码签名校验，详见 [更新日志](https://deckclip.app)。

        ### 修复

        - 修复连续快速复制时偶尔漏记的问题。
        - 修复打开旧版本的加密历史时丢失条目的问题。
        - 修复深色模式下 PDF 滚动条看不见的问题。
        """
        let page = URL(string: "https://deckclip.app")!
        return UpdateInfo(
            version: SemVer(1, 5, 0), tag: "v1.5.0", releasePageURL: page, downloadURL: page, releaseNotes: notes, publishedAt: nil,
            assetName: "Deck.dmg", assetSHA256: String(repeating: "a", count: 64), assetSize: 1024, assetVersionTag: "1.5.0"
        )
    }

    private static func click(at location: NSPoint, in window: NSWindow) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ) else { throw Failure(description: "no mouse event") }
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    /// Holds the key for quick paste in the panel, as the keyboard would.
    private static func holdQuickPasteKey(in window: NSWindow) throws {
        let (flags, keyCode): (NSEvent.ModifierFlags, UInt16) = switch DeckUserDefaults.quickPasteNumberModifier {
        case .command: (.command, 55)
        case .option: (.option, 58)
        case .control: (.control, 59)
        }
        guard let event = NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: keyCode
        ) else { throw Failure(description: "no key event") }
        NSApp.postEvent(event, atStart: false)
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

    private static func searchField(in view: NSView?) -> NoSelectTextField? {
        view.flatMap { ($0 as? NoSelectTextField) ?? $0.subviews.lazy.compactMap { searchField(in: $0) }.first }
    }

    private static func verticalHistory(in view: NSView?) -> VerticalHistoryStripView? {
        view.flatMap { ($0 as? VerticalHistoryStripView) ?? $0.subviews.lazy.compactMap { verticalHistory(in: $0) }.first }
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
        let type = clip.image != nil ? PasteboardType.png.rawValue
            : clip.files == nil ? PasteboardType.string.rawValue : PasteboardType.fileURL.rawValue
        let picture = try clip.image.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
        let snapshot = ClipboardItem.PasteboardSnapshot(
            items: [.init(
                types: [type],
                dataByType: (picture ?? clip.text.map { Data($0.utf8) }).map { [type: $0] } ?? [:],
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
        if DeckViewModel.shared.layoutMode == .vertical {
            let inset = Const.verticalWindowInset
            return NSRect(x: inset, y: inset, width: Const.verticalWindowWidth, height: scene.height - inset * 2)
        }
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
        let content = try await SCShareableContent.currentProcess
        guard let shared = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw Failure(description: "the window server does not list the picture's window")
        }
        let configuration = SCStreamConfiguration()
        // Menus and previews are windows of their own.
        let others = NSApp.windows.filter { $0 !== window && $0.isVisible && $0.frame.width > 40 }
        if !others.isEmpty, let screen = window.screen, let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
           let display = content.displays.first(where: { $0.displayID == number }) {
            let area = others.reduce(window.frame) { $0.union($1.frame) }.intersection(screen.frame)
            let numbers = Set((others + [window]).map { CGWindowID($0.windowNumber) })
            configuration.sourceRect = CGRect(x: area.minX - screen.frame.minX, y: screen.frame.maxY - area.maxY, width: area.width, height: area.height)
            configuration.width = Int(area.width * window.backingScaleFactor)
            configuration.height = Int(area.height * window.backingScaleFactor)
            configuration.colorSpaceName = CGColorSpace.sRGB
            configuration.captureResolution = .best
            configuration.showsCursor = false
            let filter = SCContentFilter(display: display, including: content.windows.filter { numbers.contains($0.windowID) })
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw Failure(description: "png encoding failed")
            }
            return try data.write(to: url)
        }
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
