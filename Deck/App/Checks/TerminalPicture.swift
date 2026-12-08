// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

/// Picture of deckclip in a terminal, for the scenes of PanelPicture that have a conversation there. deckclip really
/// runs and talks to this app; the answers are written in the scene, as in ChatPicture.
@available(macOS 26.0, *)
@MainActor
enum TerminalPicture {
    private static let columns = 92
    private static let rows = 36

    static func run(_ deckclip: String, _ turns: [ChatPicture.Turn], size: CGSize, over backdrop: NSImage, output: String) async throws {
        try await ChatPicture.withStandIn { standIn in
            DeckUserDefaults.cliBridgeEnabled = true
            DeckClipAuth.writeLocaleFile()
            DeckClipSocketService.shared.updateRunning()
            defer { DeckClipSocketService.shared.stop() }

            let screen = TerminalScreen(columns: columns, rows: rows)
            let session = try TerminalSession(deckclip, screen: screen)
            defer { session.end() }
            try await wait("deckclip did not start") { screen.text.contains("Ask anything") }
            for turn in turns {
                standIn.script = [.pause(1_200)] + turn.script
                session.type(turn.question)
                try await wait("the question is not in the field") { screen.text.contains(turn.question.suffix(12)) }
                session.type("\r")
                let words = turn.answer.split { " \n`*".contains($0) }
                try await wait("the answer is not in the terminal") { words.allSatisfy(screen.text.contains) }
                try await Task.sleep(for: .seconds(1))
            }

            let window = makeWindow(screen)
            defer { window.orderOut(nil) }
            window.orderFrontRegardless()
            try await Task.sleep(for: .seconds(1))
            guard window.backingScaleFactor == 2 else { throw PanelPicture.Failure(description: "the picture needs a Retina display as the main display") }
            let frame = CGRect(
                x: (window.frame.midX - size.width / 2).rounded(), y: (window.frame.midY - size.height / 2).rounded(), width: size.width, height: size.height
            )
            try await AIChatWindowCheck.picture(
                of: window, in: frame, over: backdrop.cgImage(forProposedRect: nil, context: nil, hints: nil), to: URL(fileURLWithPath: output)
            )
        }
    }

    private static func wait(_ problem: String, until isTrue: () -> Bool) async throws {
        for _ in 0..<300 {
            if isTrue() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw PanelPicture.Failure(description: problem)
    }

    private static func makeWindow(_ screen: TerminalScreen) -> NSWindow {
        let view = TerminalView(screen: screen)
        let window = ActiveWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = TerminalScreen.background
        window.titlebarAppearsTransparent = true
        window.title = "deckclip"
        window.contentView = view
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.center()
        return window
    }

    /// Has the coloured buttons of the window in front.
    private final class ActiveWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc(hasKeyAppearance) var pictureHasKeyAppearance: Bool { true }
        @objc(hasMainAppearance) var pictureHasMainAppearance: Bool { true }
        @objc(_hasActiveAppearance) var pictureHasActiveAppearance: Bool { true }
    }
}

/// deckclip in a pseudo terminal.
@available(macOS 26.0, *)
@MainActor
private final class TerminalSession {
    private let process = Process()
    private let terminal: FileHandle

    init(_ deckclip: String, screen: TerminalScreen) throws {
        var primary: Int32 = 0, secondary: Int32 = 0
        var size = winsize(ws_row: UInt16(screen.rows), ws_col: UInt16(screen.columns), ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&primary, &secondary, nil, nil, &size) == 0 else { throw PanelPicture.Failure(description: "no pseudo terminal") }
        terminal = FileHandle(fileDescriptor: primary, closeOnDealloc: true)
        let inside = FileHandle(fileDescriptor: secondary, closeOnDealloc: true)
        // script gives deckclip a terminal of its own to control, which Process cannot.
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", deckclip]
        process.environment = [
            "HOME": ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] ?? "", "PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "COLORTERM": "truecolor",
            "LANG": "en_US.UTF-8", "DECKCLIP_LANG": "en", "DECKCLIP_DISABLE_COMPLETION_SOUND": "1", "DECKCLIP_SOCKET": DeckClipSocketService.socketPath,
            "DECKCLIP_TOKEN": URL(fileURLWithPath: DeckClipSocketService.socketPath).deletingLastPathComponent().appendingPathComponent("deckclip_token").path
        ]
        process.standardInput = inside
        process.standardOutput = inside
        process.standardError = inside
        terminal.readabilityHandler = { handle in
            let data = handle.availableData
            Task { @MainActor in
                // As terminals do when they are asked for their colours and kind.
                if screen.read(data) { handle.write(Data("\u{1B}]10;rgb:dede/dede/dede\u{1B}\\\u{1B}]11;rgb:1c1c/1c1c/1e1e\u{1B}\\\u{1B}[?62c".utf8)) }
            }
        }
        try process.run()
    }

    func type(_ text: String) {
        terminal.write(Data(text.utf8))
    }

    func end() {
        terminal.readabilityHandler = nil
        process.terminate()
    }
}

/// What a terminal shows, for the sequences that deckclip writes.
@MainActor
private final class TerminalScreen {
    static let background = NSColor(srgbRed: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255, alpha: 1)
    static let foreground = NSColor(white: 0.87, alpha: 1)

    struct Style: Equatable {
        var foreground = TerminalScreen.foreground
        var background: NSColor?
        var isBold = false
        var isDim = false
        var isItalic = false
        var isUnderlined = false
        var isReversed = false
    }

    struct Cell {
        var character: Character = " "
        var style = Style()
    }

    let columns: Int
    let rows: Int
    private(set) var cells: [[Cell]]
    private var row = 0
    private var column = 0
    private var style = Style()
    /// What ended in the middle of a character or a sequence.
    private var rest = Data()

    init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
        cells = Array(repeating: Array(repeating: Cell(), count: columns), count: rows)
    }

    var text: String {
        cells.map { String($0.map(\.character)) }.joined(separator: "\n")
    }

    /// Whether the terminal was asked what it is.
    func read(_ data: Data) -> Bool {
        rest += data
        guard let text = String(data: rest, encoding: .utf8) else { return false }
        rest = Data()
        var isAsked = false
        var characters = Substring(text)
        // Characters and not scalars, except that a return and a line feed are one character.
        while let first = characters.first {
            guard first == "\u{1B}" else {
                characters.removeFirst()
                write(first)
                continue
            }
            guard let sequence = Self.sequence(at: characters) else {
                rest = Data(characters.utf8)
                return isAsked
            }
            characters = characters.dropFirst(sequence.count)
            if sequence == "\u{1B}[c" { isAsked = true }
            if sequence.hasPrefix("\u{1B}["), let kind = sequence.last { control(kind, String(sequence.dropFirst(2).dropLast())) }
        }
        return isAsked
    }

    /// The escape sequence that a text begins with, or nil while it is not complete.
    private static func sequence(at text: Substring) -> Substring? {
        guard let kind = text.dropFirst().first else { return nil }
        switch kind {
        case "[":
            return text.dropFirst(2).firstIndex { ("@"..."~").contains($0) }.map { text[...$0] }
        case "]", "_", "P":
            let ends = [text.range(of: "\u{1B}\\")?.upperBound, text.firstIndex(of: "\u{07}").map { text.index(after: $0) }].compactMap { $0 }
            return ends.min().map { text[..<$0] }
        default:
            return text.prefix(2)
        }
    }

    private func write(_ character: Character) {
        switch character {
        case "\r\n": (row, column) = (min(row + 1, rows - 1), 0)
        case "\n": row = min(row + 1, rows - 1)
        case "\r": column = 0
        case "\u{08}": column = max(0, column - 1)
        default:
            guard column < columns, character.unicodeScalars.allSatisfy({ $0.value >= 0x20 }) else { return }
            cells[row][column] = Cell(character: character, style: style)
            column += 1
        }
    }

    private func control(_ kind: Character, _ parameters: String) {
        let numbers = parameters.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        switch kind {
        case "H":
            row = max(0, min(rows - 1, (numbers.first ?? 1) - 1))
            column = max(0, min(columns - 1, (numbers.count > 1 ? numbers[1] : 1) - 1))
        case "K":
            for place in column..<max(column, columns) { cells[row][place] = Cell(style: Style(background: style.background)) }
        case "J":
            cells = Array(repeating: Array(repeating: Cell(), count: columns), count: rows)
        case "m":
            select(numbers)
        default:
            break
        }
    }

    private func select(_ numbers: [Int]) {
        var numbers = numbers[...]
        func color() -> NSColor? {
            guard numbers.count >= 4, numbers.removeFirst() == 2 else { return nil }
            let parts = (0..<3).map { _ in CGFloat(numbers.removeFirst()) / 255 }
            return NSColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: 1)
        }
        while let number = numbers.popFirst() {
            switch number {
            case 0: style = Style()
            case 1: style.isBold = true
            case 2: style.isDim = true
            case 3: style.isItalic = true
            case 4: style.isUnderlined = true
            case 7: style.isReversed = true
            case 30...37: style.foreground = Self.palette[number - 30]
            case 38: style.foreground = color() ?? style.foreground
            case 39: style.foreground = Self.foreground
            case 48: style.background = color()
            case 49: style.background = nil
            default: break
            }
        }
    }

    private static let palette: [NSColor] = [.black, .systemRed, .systemGreen, .systemYellow, .systemBlue, .systemPurple, .systemTeal, .white]
}

@available(macOS 26.0, *)
private final class TerminalView: NSView {
    private static let fontSize: CGFloat = 13
    private static let padding: CGFloat = 10
    private static let top: CGFloat = 8
    private static let cell: CGSize = {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        return CGSize(width: ("0" as NSString).size(withAttributes: [.font: font]).width, height: 18)
    }()

    private let screen: TerminalScreen

    override var isFlipped: Bool { true }

    init(screen: TerminalScreen) {
        self.screen = screen
        super.init(frame: NSRect(
            x: 0, y: 0, width: (CGFloat(screen.columns) * Self.cell.width + Self.padding * 2).rounded(.up), height: Self.top + CGFloat(screen.rows) * Self.cell.height + Self.padding
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        TerminalScreen.background.setFill()
        bounds.fill()
        for (row, cells) in screen.cells.enumerated() {
            for (column, cell) in cells.enumerated() {
                let place = NSRect(
                    x: Self.padding + CGFloat(column) * Self.cell.width, y: Self.top + CGFloat(row) * Self.cell.height, width: Self.cell.width, height: Self.cell.height
                )
                draw(cell, in: place)
            }
        }
    }

    private func draw(_ cell: TerminalScreen.Cell, in place: NSRect) {
        let style = cell.style
        let ink = style.isReversed ? style.background ?? TerminalScreen.background : style.foreground
        if let ground = style.isReversed ? style.foreground : style.background {
            ground.setFill()
            // To whole pixels, so there is no line between two cells.
            backingAlignedRect(place, options: .alignAllEdgesNearest).fill()
        }
        // Blocks fill their half of the cell. The font's are made for its own line height.
        if cell.character == "▀" || cell.character == "▄" {
            ink.setFill()
            let half = NSRect(x: place.minX, y: cell.character == "▀" ? place.minY : place.midY, width: place.width, height: place.height / 2)
            return backingAlignedRect(half, options: .alignAllEdgesNearest).fill()
        }
        guard cell.character != " " else { return }
        var font = NSFont.monospacedSystemFont(ofSize: Self.fontSize, weight: style.isBold ? .semibold : .regular)
        if style.isItalic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: style.isDim ? ink.withAlphaComponent(0.6) : ink]
        if style.isUnderlined { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        let text = String(cell.character) as NSString
        let height = text.size(withAttributes: attributes).height
        text.draw(at: NSPoint(x: place.minX, y: place.midY - height / 2), withAttributes: attributes)
    }
}
#endif
