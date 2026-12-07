// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation
import SwiftUI

/// Opens a menu like those of the settings window in a window of its own: the bar is too small to
/// hold one. An entry can open another menu beside it as soon as the pointer rests on it. The chat
/// window keeps the keyboard and hands the keys on.
@Observable
final class AIChatMenu {
    private(set) var isOpen = false

    /// The view of the button, which the menu opens at.
    @ObservationIgnored weak var anchor: NSView?
    /// The menu, and what is open beside it.
    @ObservationIgnored private(set) var levels: [AIChatMenuLevel] = []
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var closedByPress: TimeInterval = 0
    @ObservationIgnored private var isAbove = false
    /// Whether the keys go to the submenu.
    @ObservationIgnored private var isInSubmenu = false
    @ObservationIgnored private var waiting: Task<Void, Never>?
    /// Where the pointer was when it last came to an entry.
    @ObservationIgnored private var lastPointer = CGPoint.zero
    @ObservationIgnored var pointer: () -> CGPoint = { NSEvent.mouseLocation }
    #if DEBUG
    /// The menu that was opened last, for the chat window check.
    static weak var last: AIChatMenu?
    #endif

    private static let gap: CGFloat = 8
    private static let submenuGap: CGFloat = 4
    private static let widthLimit: CGFloat = 400

    func toggle(_ entries: [SettingsMenuEntry], isTrailing: Bool = false) {
        guard !isOpen else {
            close()
            return
        }
        // The press that closed the menu reaches its button too.
        guard ProcessInfo.processInfo.systemUptime - closedByPress > 0.3, !entries.isEmpty, let anchor, let parent = anchor.window else { return }
        open(entries, at: parent.convertToScreen(anchor.convert(anchor.bounds, to: nil)), isTrailing: isTrailing, in: parent)
    }

    private func open(_ entries: [SettingsMenuEntry], at button: CGRect, isTrailing: Bool, in parent: NSWindow) {
        guard let bounds = bounds(around: parent) else { return }
        let model = SettingsMenuModel(entries: entries)
        // Nothing is chosen yet, and the pointer is on the button.
        model.highlighted = nil
        let natural = SettingsMenuMetrics.size(for: model, minimumWidth: 188)
        let above = bounds.maxY - button.maxY - Self.gap
        let below = button.minY - Self.gap - bounds.minY
        isAbove = above >= min(natural.height, SettingsMenuMetrics.maximumHeight) || above >= below
        let size = size(for: natural, height: isAbove ? above : below)
        let x = isTrailing ? button.maxX - size.width : button.minX
        let frame = CGRect(
            x: max(bounds.minX, min(x, bounds.maxX - size.width)), y: isAbove ? button.maxY + Self.gap : button.minY - Self.gap - size.height,
            width: size.width, height: size.height
        )
        model.onPointer = { [weak self] in self?.pointerEntered($0) }
        model.onSubmenu = { [weak self] in self?.openSubmenu($0, takesKeys: true) }
        show(model, at: frame, of: natural, from: isTrailing ? (isAbove ? .bottomTrailing : .topTrailing) : (isAbove ? .bottomLeading : .topLeading), in: parent)
        isOpen = true
        observe(parent)
        #if DEBUG
        Self.last = self
        #endif
    }

    private func bounds(around parent: NSWindow) -> CGRect? {
        (parent.screen ?? NSScreen.main)?.visibleFrame.insetBy(dx: SettingsMenuMetrics.margin, dy: SettingsMenuMetrics.margin)
    }

    private func size(for natural: CGSize, height limit: CGFloat) -> CGSize {
        let height = min(natural.height, SettingsMenuMetrics.maximumHeight, limit)
        return CGSize(width: min(Self.widthLimit, natural.width + (height < natural.height ? SettingsMenuMetrics.scrollGutter : 0)), height: height)
    }

    private func show(_ model: SettingsMenuModel, at frame: CGRect, of natural: CGSize, from corner: UnitPoint, in parent: NSWindow) {
        model.dismiss = { [weak self] in self?.close() }
        let panel = SettingsMenuPanel(model: model, size: frame.size, scrolls: frame.height < natural.height) { _ in }
        levels.append(AIChatMenuLevel(panel, model: model, frame: frame, from: corner, in: parent))
    }

    // MARK: - Submenus

    /// Entries the pointer only crosses on its way to the open submenu are left alone.
    private func pointerEntered(_ index: Int) {
        guard let menu = levels.first else { return }
        let (from, to) = (lastPointer, pointer())
        lastPointer = to
        waiting?.cancel()
        guard index != menu.model?.highlighted || isInSubmenu else { return }
        let submenu = levels.dropFirst().first
        let isOnItsWay = submenu.map { Self.leads(from: from, to: to, into: $0.frame) } ?? false
        guard isOnItsWay else {
            settle(on: index)
            return
        }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, let submenu, !submenu.frame.contains(self.pointer()) else { return }
            self.settle(on: index)
        }
    }

    private func settle(on index: Int) {
        guard let menu = levels.first?.model else { return }
        isInSubmenu = false
        menu.highlighted = index
        closeSubmenu()
        guard menu.entries[index].submenu != nil else { return }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            if !Task.isCancelled { self?.openSubmenu(index, takesKeys: false) }
        }
    }

    /// Whether going on from `to` as from `from` ends in `frame`.
    static func leads(from: CGPoint, to: CGPoint, into frame: CGRect) -> Bool {
        let edge = frame.midX > to.x ? frame.minX : frame.maxX
        let (step, distance) = (to.x - from.x, edge - to.x)
        guard step * distance > 0 else { return false }
        let end = to.y + (to.y - from.y) / step * distance
        return end > frame.minY - 30 && end < frame.maxY + 30
    }

    private func openSubmenu(_ index: Int, takesKeys: Bool) {
        waiting?.cancel()
        guard let menu = levels.first, let model = menu.model, let submenu = model.entries[index].submenu, let parent = menu.window.parent,
              let bounds = bounds(around: parent), let anchor = model.anchors.object(forKey: index as NSNumber), let window = anchor.window else { return }
        if levels.count > 1, model.highlighted == index {
            if takesKeys { enterSubmenu() }
            return
        }
        closeSubmenu()
        model.highlighted = index
        let row = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        switch submenu {
        case .entries(let make):
            let submodel = SettingsMenuModel(entries: make())
            submodel.highlighted = nil
            submodel.onPointer = { [weak self, weak submodel] in
                self?.waiting?.cancel()
                self?.isInSubmenu = true
                submodel?.highlighted = $0
            }
            let natural = SettingsMenuMetrics.size(for: submodel, minimumWidth: 168)
            let frame = place(size(for: natural, height: bounds.height), beside: menu.frame, at: row, in: bounds)
            show(submodel, at: frame, of: natural, from: frame.minX > menu.frame.minX ? .leading : .trailing, in: parent)
            if takesKeys { enterSubmenu() }
        case .card(let make):
            let card = make()
            let size = NSHostingView(rootView: card).fittingSize
            let frame = place(size, beside: menu.frame, at: row, in: bounds)
            let content = card.frame(width: size.width, height: size.height).modifier(SettingsMenuSurface())
            levels.append(AIChatMenuLevel(content, model: nil, frame: frame, from: frame.minX > menu.frame.minX ? .leading : .trailing, in: parent))
        }
    }

    /// Beside the menu, on the side with room for it, and with its first line beside the entry. It ends
    /// where the menu ends: below that is the message field.
    private func place(_ size: CGSize, beside menu: CGRect, at row: CGRect, in bounds: CGRect) -> CGRect {
        let right = menu.maxX + Self.submenuGap
        let x = right + size.width <= bounds.maxX ? right : menu.minX - Self.submenuGap - size.width
        var y = row.maxY + SettingsMenuMetrics.padding - size.height
        if isAbove { y = max(y, menu.minY) }
        return CGRect(x: max(bounds.minX, x), y: max(bounds.minY, min(y, bounds.maxY - size.height)), width: size.width, height: size.height)
    }

    /// Gives the keys to the submenu.
    private func enterSubmenu() {
        guard levels.count > 1, let submenu = levels[1].model else { return }
        isInSubmenu = true
        submenu.highlighted = submenu.entries.firstIndex { $0.isChecked && $0.isSelectable } ?? submenu.entries.firstIndex { $0.isSelectable }
        submenu.scrollTarget = submenu.highlighted
    }

    private func closeSubmenu() {
        waiting?.cancel()
        isInSubmenu = false
        while levels.count > 1 { levels.removeLast().close() }
    }

    // MARK: - Closing

    func close() {
        guard isOpen else { return }
        waiting?.cancel()
        isInSubmenu = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        levels.forEach { $0.close() }
        levels = []
        isOpen = false
    }

    private func observe(_ parent: NSWindow) {
        let presses = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            guard let self, !self.levels.contains(where: { $0.frame.contains(self.pointer()) }) else { return event }
            if event.type != .scrollWheel { self.closedByPress = ProcessInfo.processInfo.systemUptime }
            self.close()
            return event
        }
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            event.window === parent && self?.handle(event) == true ? nil : event
        }
        monitors = [presses, keys].compactMap { $0 }
        for name in [NSWindow.didResignKeyNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
        }
    }

    func handle(_ event: NSEvent) -> Bool {
        guard let menu = levels.first?.model else { return false }
        let submenu = levels.count > 1 ? levels[1].model : nil
        let (left, right): (UInt16, UInt16) = (123, 124)
        switch event.keyCode {
        case right:
            if !isInSubmenu, let highlighted = menu.highlighted, menu.entries[highlighted].submenu != nil { menu.choose(highlighted) }
            return true
        case left:
            closeSubmenu()
            return true
        default:
            // What is typed while a list with a search is open beside the menu is meant for it.
            if let submenu, isInSubmenu || submenu.searchable { return submenu.handle(event) }
            let before = menu.highlighted
            let isTaken = menu.handle(event)
            if menu.highlighted != before { closeSubmenu() }
            return isTaken
        }
    }
}

/// One menu on the screen: the first, or the one beside it.
final class AIChatMenuLevel {
    /// Nil for a card, which has no entries.
    let model: SettingsMenuModel?
    let window: NSWindow
    /// Where the menu is seen on the screen. Its window is larger, for the shadow.
    let frame: CGRect

    init(_ content: some View, model: SettingsMenuModel?, frame: CGRect, from corner: UnitPoint, in parent: NSWindow) {
        self.model = model
        self.frame = frame
        let inset = AIChatMetrics.shadowInset
        window = AIChatMenuWindow(contentRect: frame.insetBy(dx: -inset, dy: -inset), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = parent.level
        window.collectionBehavior = parent.collectionBehavior
        window.sharingType = parent.sharingType
        window.appearance = parent.effectiveAppearance
        window.contentView = AIChatHostingView(rootView: content.modifier(AIChatMenuEntrance(corner: corner)).padding(inset))
        window.alphaValue = AIChatMotion.isReduced ? 1 : 0
        parent.addChildWindow(window, ordered: .above)
        guard !AIChatMotion.isReduced else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            window.animator().alphaValue = 1
        }
    }

    func close() {
        let window = window
        guard !AIChatMotion.isReduced else {
            Self.remove(window)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.09
            window.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { Self.remove(window) }
        }
    }

    private static func remove(_ window: NSWindow) {
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
    }
}

/// Never takes the keyboard from the chat window.
private final class AIChatMenuWindow: ClearGlassPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets a menu grow a little out of the corner at its button.
private struct AIChatMenuEntrance: ViewModifier {
    let corner: UnitPoint
    @State private var isThere = AIChatMotion.isReduced

    func body(content: Content) -> some View {
        content
            .scaleEffect(isThere ? 1 : 0.95, anchor: corner)
            .onAppear { withAnimation(.spring(response: 0.24, dampingFraction: 0.8)) { isThere = true } }
    }
}

/// Tells a menu where its button is.
struct AIChatMenuAnchor: NSViewRepresentable {
    let menu: AIChatMenu

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        menu.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        menu.anchor = view
    }
}
