// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation
import SwiftUI

/// Opens a menu like those of the settings window in a window of its own: the bar is too small to
/// hold one. An entry can open another menu beside it as soon as the pointer rests on it. The chat
/// window keeps the keyboard and hands the keys on. The clipboard panel opens one at the pointer.
@Observable
final class AIChatMenu {
    private(set) var isOpen = false

    /// The view of the button, which the menu opens at.
    @ObservationIgnored weak var anchor: NSView?
    /// The menu, and what is open beside it.
    @ObservationIgnored private(set) var levels: [AIChatMenuLevel] = []
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var touches: TouchMonitor?
    /// A finger beside a menu at the pointer only closes it. Clicks close it before they get here.
    @ObservationIgnored private var shield: TouchShield?
    @ObservationIgnored private var closedByPress: TimeInterval = 0
    @ObservationIgnored private var isAbove = false
    /// Whether the keys go to the submenu.
    @ObservationIgnored private var isInSubmenu = false
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var aim = SubmenuAim()
    /// Follows the pointer while a submenu is open.
    @ObservationIgnored private var following: Task<Void, Never>?
    /// The entry under a pointer that is on its way to the submenu.
    @ObservationIgnored private var crossed: Int?
    @ObservationIgnored var pointer: () -> CGPoint = { NSEvent.mouseLocation }
    @ObservationIgnored var onClose: () -> Void = {}
    /// The finger on the screen, and where it was when the menu opened under it.
    @ObservationIgnored private var finger: CGPoint?
    @ObservationIgnored private var restingPlace: CGPoint?
    /// What the finger has slid to.
    @ObservationIgnored private var slid: (menu: SettingsMenuModel?, entry: Int?)?
    /// Whether the menu is at the pointer instead of at a button.
    @ObservationIgnored private var isAtPointer = false
    #if DEBUG
    /// The menu that was opened last, for the chat window check.
    static weak var last: AIChatMenu?
    #endif

    private static let gap: CGFloat = 8
    private static let submenuGap: CGFloat = 4
    private static let widthLimit: CGFloat = 400
    /// How far a resting finger strays. The menu opens right beside it.
    private static let slip: CGFloat = 10
    /// A pointer that stops on another entry on its way means that entry.
    private static let restBeforeSwitch: TimeInterval = 0.2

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

    /// Opens a menu at `point` on the screen, below it or, without room for that, above it. A press beside
    /// the menu only closes it, and `handle` has to be given the keys.
    func open(_ entries: [SettingsMenuEntry], at point: CGPoint, in parent: NSWindow) {
        guard !isOpen, let bounds = bounds(around: parent) else { return }
        isAtPointer = true
        let model = SettingsMenuModel(entries: entries, searchable: false, rowHeight: SettingsMenuMetrics.compactRowHeight)
        model.highlighted = nil
        // A finger that is gone may have left without a word, when macOS made it the mouse. The pointer opens menus elsewhere.
        restingPlace = finger.flatMap { hypot($0.x - point.x, $0.y - point.y) < Self.slip ? $0 : nil }
        let natural = SettingsMenuMetrics.size(for: model, minimumWidth: 188)
        let below = point.y - bounds.minY
        let above = bounds.maxY - point.y
        isAbove = below < natural.height && above > below
        let size = size(for: natural, height: bounds.height, maximum: bounds.height)
        let isLeft = point.x + size.width > bounds.maxX
        let frame = CGRect(
            x: max(bounds.minX, isLeft ? point.x - size.width : point.x),
            y: max(bounds.minY, min(isAbove ? point.y : point.y - size.height, bounds.maxY - size.height)),
            width: size.width, height: size.height
        )
        model.onPointer = { [weak self] in self?.pointerEntered($0) }
        model.onSubmenu = { [weak self] in self?.openSubmenu($0, takesKeys: true) }
        let corner: UnitPoint = isAbove ? (isLeft ? .bottomTrailing : .bottomLeading) : (isLeft ? .topTrailing : .topLeading)
        show(model, at: frame, of: natural, from: corner, in: parent)
        isOpen = true
        observe(parent)
        #if DEBUG
        Self.last = self
        #endif
    }

    private func bounds(around parent: NSWindow) -> CGRect? {
        (parent.screen ?? NSScreen.main)?.visibleFrame.insetBy(dx: SettingsMenuMetrics.margin, dy: SettingsMenuMetrics.margin)
    }

    private func size(for natural: CGSize, height limit: CGFloat, maximum: CGFloat = SettingsMenuMetrics.maximumHeight) -> CGSize {
        let height = min(natural.height, maximum, limit)
        return CGSize(width: min(Self.widthLimit, natural.width + (height < natural.height ? SettingsMenuMetrics.scrollGutter : 0)), height: height)
    }

    private func show(_ model: SettingsMenuModel, at frame: CGRect, of natural: CGSize, from corner: UnitPoint, in parent: NSWindow) {
        model.dismiss = { [weak self] in self?.close() }
        model.onFinger = { [weak self] in self?.follow($0, at: $1) }
        let panel = SettingsMenuPanel(model: model, size: frame.size, scrolls: frame.height < natural.height) { _ in }
        levels.append(AIChatMenuLevel(panel, model: model, frame: frame, from: corner, in: parent))
    }

    // MARK: - Submenus

    /// Entries the pointer only crosses on its way to the open submenu are left alone.
    private func pointerEntered(_ index: Int) {
        guard let menu = levels.first else { return }
        waiting?.cancel()
        crossed = nil
        guard levels.count > 1 else {
            if index != menu.model?.highlighted { settle(on: index) }
            return
        }
        aim.move(to: finger ?? pointer(), at: ProcessInfo.processInfo.systemUptime)
        if index == menu.model?.highlighted {
            // Back from the submenu to the entry that it belongs to.
            isInSubmenu = false
            levels[1].model?.highlighted = nil
        } else if aim.course(to: levels[1].frame) == .toSubmenu {
            crossed = index
        } else {
            settle(on: index)
        }
    }

    /// Looks at the way of the pointer as long as the submenu is open, and gives up the submenu as soon as
    /// a pointer that crosses other entries turns away from it or stops.
    private func followPointer() {
        following?.cancel()
        aim.forget()
        crossed = nil
        following = Task { [weak self] in
            var stillSince: TimeInterval?
            while !Task.isCancelled {
                guard let self, self.levels.count > 1 else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.aim.move(to: self.finger ?? self.pointer(), at: now)
                if let crossed = self.crossed {
                    switch self.aim.course(to: self.levels[1].frame) {
                    case .toSubmenu:
                        stillSince = nil
                    case .elsewhere:
                        self.settle(on: crossed)
                        return
                    case .still:
                        let since = stillSince ?? now
                        stillSince = since
                        if now - since > Self.restBeforeSwitch {
                            self.settle(on: crossed)
                            return
                        }
                    }
                } else {
                    stillSince = nil
                }
                try? await Task.sleep(for: .milliseconds(12))
            }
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
            let submodel = SettingsMenuModel(
                entries: make(), searchable: isAtPointer ? false : nil,
                rowHeight: isAtPointer ? SettingsMenuMetrics.compactRowHeight : SettingsMenuMetrics.rowHeight
            )
            submodel.highlighted = nil
            submodel.onPointer = { [weak self, weak submodel] in
                self?.waiting?.cancel()
                self?.crossed = nil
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
        followPointer()
    }

    /// Beside the menu, on the side with room for it, and with its first line beside the entry. It ends
    /// where the menu ends: below that is the message field.
    private func place(_ size: CGSize, beside menu: CGRect, at row: CGRect, in bounds: CGRect) -> CGRect {
        let right = menu.maxX + Self.submenuGap
        let x = right + size.width <= bounds.maxX ? right : menu.minX - Self.submenuGap - size.width
        var y = row.maxY + SettingsMenuMetrics.padding - size.height
        if isAbove, !isAtPointer { y = max(y, menu.minY) }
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
        following?.cancel()
        crossed = nil
        isInSubmenu = false
        while levels.count > 1 { levels.removeLast().close() }
    }

    // MARK: - Fingers

    /// A finger that opened the menu can slide to an entry without being lifted, and chooses it by leaving.
    /// `place` is on the screen.
    func follow(_ phase: TouchFollower.Phase, at place: CGPoint) {
        switch phase {
        case .came:
            (finger, restingPlace, slid) = (place, nil, nil)
        case .moved:
            finger = place
            guard isOpen, let restingPlace else { return }
            if slid == nil, hypot(place.x - restingPlace.x, place.y - restingPlace.y) < Self.slip { return }
            slide(to: place)
        case .left:
            let chosen = slid
            (finger, restingPlace, slid) = (nil, nil, nil)
            if isOpen, let index = chosen?.entry { chosen?.menu?.choose(index) }
        case .lost:
            // macOS makes the secondary button of a resting finger, which opens the menu and goes on from here.
            break
        }
    }

    /// Follows a finger that took hold of an entry, or of the button, whose menu `open` opens.
    func follow(_ phase: TouchDrag.Phase, at place: CGPoint, open: (() -> Void)? = nil) {
        switch phase {
        case .began:
            follow(.came, at: place)
            if let open, !isOpen { open() }
            restingPlace = place
            if open == nil { slide(to: place) }
        case .moved: follow(.moved, at: place)
        case .ended: follow(.left, at: place)
        case .cancelled: (finger, restingPlace, slid) = (nil, nil, nil)
        }
    }

    private func slide(to place: CGPoint) {
        let level = levels.last { $0.frame.contains(place) }
        let entry = level.flatMap { $0.model?.entry(at: $0.window.convertPoint(fromScreen: place)) }
        let isNew = slid?.menu !== level?.model || slid?.entry != entry
        slid = (level?.model, entry)
        guard isNew else { return }
        if let entry {
            level?.model?.pointerEntered(entry)
        } else if levels.count == 1 {
            levels.first?.model?.highlighted = nil
        }
    }

    // MARK: - Closing

    func close() {
        guard isOpen else { return }
        waiting?.cancel()
        following?.cancel()
        crossed = nil
        isInSubmenu = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        touches = nil
        shield?.removeFromSuperview()
        shield = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        levels.forEach { $0.close() }
        levels = []
        isOpen = false
        isAtPointer = false
        (restingPlace, slid) = (nil, nil)
        onClose()
    }

    private func observe(_ parent: NSWindow) {
        let presses = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            guard let self, !self.levels.contains(where: { $0.frame.contains(self.pointer()) }) else { return event }
            // Fingers that leave the trackpad after a click with two of them also end a scroll that never moved.
            if event.type == .scrollWheel, event.scrollingDeltaX == 0, event.scrollingDeltaY == 0 { return event }
            if event.type != .scrollWheel { self.closedByPress = ProcessInfo.processInfo.systemUptime }
            let isSwallowed = self.isAtPointer && event.type == .leftMouseDown
            self.close()
            return isSwallowed ? nil : event
        }
        let keys = isAtPointer ? nil : NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            event.window === parent && self?.handle(event) == true ? nil : event
        }
        // A panel that never had the keyboard does not notice when the person goes on in another app.
        let elsewhere = !isAtPointer ? nil : NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.close()
        }
        // The mouse never gets to what this does: it has no resting place.
        let slides = restingPlace == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDragged, .rightMouseUp]) { [weak self] event in
            self?.follow(event.type == .rightMouseUp ? .left : .moved, at: NSEvent.mouseLocation)
            return event
        }
        monitors = [presses, keys, elsewhere, slides].compactMap { $0 }
        touches = parent.contentView.map { content in
            TouchMonitor.touches(on: content) { [weak self] _ in
                self?.closedByPress = ProcessInfo.processInfo.systemUptime
                self?.close()
            }
        }
        if isAtPointer, let content = parent.contentView { shield = TouchShield(over: content) }
        for name in [NSWindow.didResignKeyNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
        }
    }

    /// The entry that Return chooses.
    var highlightedTitle: String? {
        let model = isInSubmenu && levels.count > 1 ? levels[1].model : levels.first?.model
        return model.flatMap { model in model.highlighted.map { model.entries[$0].title } }
    }

    func highlightFirst() {
        levels.first?.model?.move(1)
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
struct AIChatMenuAnchor: View {
    let menu: AIChatMenu
    /// What a tap on the button does, for a finger that rests on it and goes on to an entry.
    let open: () -> Void

    var body: some View {
        AIChatMenuPlace(menu: menu)
            .background(TouchHoldArea(rest: SettingsMenuMetrics.holdDuration) { menu.follow($0, at: $1.placeOnScreen, open: open) })
    }
}

private struct AIChatMenuPlace: NSViewRepresentable {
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
