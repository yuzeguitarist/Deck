// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

/// Owns the menu of one settings surface (the detail column, a sheet) and the monitors
/// that close it. Attach with `settingsMenuHost()` at the root of that surface.
@MainActor
final class SettingsMenuHostState: ObservableObject {
    nonisolated static let coordinateSpace = "settings.menu.host"

    struct Presentation: Identifiable {
        enum Content {
            case menu(SettingsMenuModel)
            /// A card of information, at the size it measured.
            case card(AnyView, size: CGSize)
        }

        let id = UUID()
        let owner: UUID
        let content: Content
        let anchor: CGRect
        let alignment: SettingsMenuLayout.Alignment
        let offset: CGFloat
        let minimumWidth: CGFloat
    }

    @Published private(set) var presentation: Presentation?
    /// Whether the pointer is over the open menu or card; a press anywhere else closes it.
    var isPointerInside = false
    /// Lies behind everything the host covers.
    fileprivate weak var home: NSView?
    /// Lies behind the open menu or card. A finger has no place before it comes down.
    fileprivate weak var surface: NSView?

    private weak var window: NSWindow?
    private var monitors: [Any] = []
    private var touches: TouchMonitor?
    private var observers: [NSObjectProtocol] = []
    private var pointerDismissal: (owner: UUID, time: TimeInterval)?

    func isOpen(_ owner: UUID) -> Bool {
        presentation?.owner == owner
    }

    func toggle(
        owner: UUID,
        anchor: CGRect,
        alignment: SettingsMenuLayout.Alignment,
        offset: CGFloat,
        minimumWidth: CGFloat,
        searchable: Bool?,
        entries: [SettingsMenuEntry]
    ) {
        guard beginToggle(owner), !entries.isEmpty else { return }
        let model = SettingsMenuModel(entries: entries, searchable: searchable)
        model.dismiss = { [weak self] in self?.dismiss() }
        present(Presentation(
            owner: owner,
            content: .menu(model),
            anchor: anchor,
            alignment: alignment,
            offset: offset,
            minimumWidth: minimumWidth
        ))
    }

    /// Opens a card of information under `anchor`, or closes it when it is open.
    func toggleCard<Card: View>(owner: UUID, anchor: CGRect, alignment: SettingsMenuLayout.Alignment, card: Card) {
        guard beginToggle(owner) else { return }
        let size = NSHostingView(rootView: card).fittingSize
        present(Presentation(
            owner: owner,
            content: .card(AnyView(card), size: size),
            anchor: anchor,
            alignment: alignment,
            offset: 0,
            minimumWidth: 0
        ))
    }

    /// Whether the open menu or card is at a place in the window.
    func covers(_ place: NSPoint) -> Bool {
        presentation != nil && surface?.shows(place) == true
    }

    /// Follows a finger that opened the menu of a button by resting on it, without being lifted since.
    func follow(_ phase: TouchDrag.Phase, at place: CGPoint, from owner: UUID, open: () -> Void) {
        if case .began = phase, !isOpen(owner) { return open() }
        if isOpen(owner), case .menu(let model)? = presentation?.content { model.follow(phase, at: place) }
    }

    /// Closes what is open; false when the press should not open anything.
    private func beginToggle(_ owner: UUID) -> Bool {
        if isOpen(owner) {
            dismiss()
            return false
        }
        // The press that closed this menu from outside is the same press that reaches its button.
        if let pointerDismissal, pointerDismissal.owner == owner,
           ProcessInfo.processInfo.systemUptime - pointerDismissal.time < 0.3 {
            self.pointerDismissal = nil
            return false
        }
        dismiss()
        return true
    }

    /// The host whose menu or card is open and takes the keys.
    private(set) static weak var open: SettingsMenuHostState?

    private func present(_ newPresentation: Presentation) {
        presentation = newPresentation
        Self.open = self
        window = home?.window
        installMonitors()
    }

    private func dismiss(byPressFor owner: UUID) {
        pointerDismissal = (owner, ProcessInfo.processInfo.systemUptime)
        dismiss()
    }

    func dismiss() {
        guard presentation != nil else { return }
        removeMonitors()
        presentation = nil
        Self.open = nil
        isPointerInside = false
        #if DEBUG
        placedFrame = nil
        placementBounds = nil
        #endif
    }

    #if DEBUG
    /// The host of the settings detail column, and how to open each menu button in it, for the settings check.
    nonisolated(unsafe) static weak var debugCurrent: SettingsMenuHostState?
    var debugSize: CGSize = .zero
    private(set) var debugTriggers: [UUID: (frame: CGRect, open: () -> Void)] = [:]
    /// Where the open menu was placed and the bounds it had to stay in, in host coordinates.
    private(set) var placedFrame: CGRect?
    private(set) var placementBounds: CGRect?

    func didPlace(_ frame: CGRect, in bounds: CGRect) {
        placedFrame = frame
        placementBounds = bounds
    }

    func debugRegister(_ owner: UUID, frame: CGRect, open: @escaping () -> Void) {
        debugTriggers[owner] = (frame, open)
        Self.debugCurrent = self
    }

    func debugUnregister(_ owner: UUID) {
        debugTriggers[owner] = nil
    }
    #endif

    private func installMonitors() {
        removeMonitors()
        let pointerEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: pointerEvents, handler: { [weak self] event in
            guard let self, let presentation = self.presentation else { return event }
            if event.window !== self.window || !self.isPointerInside { self.dismiss(byPressFor: presentation.owner) }
            return event
        }) {
            monitors.append(monitor)
        }
        touches = window?.contentView.map { content in
            TouchMonitor.touches(on: content) { [weak self] place in
                guard let self, let presentation = self.presentation, !self.covers(place) else { return }
                self.dismiss(byPressFor: presentation.owner)
            }
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            guard let self, self.presentation != nil else { return event }
            if !self.isPointerInside { self.dismiss() }
            return event
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self, let presentation = self.presentation, event.window === self.window else { return event }
            switch presentation.content {
            case .menu(let model):
                return model.handle(event) ? nil : event
            case .card:
                // A card takes no keys: Escape closes it, anything else goes on to the window.
                guard event.keyCode == 53 else { return event }
                self.dismiss()
                return nil
            }
        }) {
            monitors.append(monitor)
        }

        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didResignKeyNotification,
            NSWindow.didResizeNotification,
            NSWindow.willCloseNotification
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            })
        }
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        })
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        touches = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }
}

private struct SettingsMenuHostKey: EnvironmentKey {
    static let defaultValue: SettingsMenuHostState? = nil
}

extension EnvironmentValues {
    var settingsMenuHost: SettingsMenuHostState? {
        get { self[SettingsMenuHostKey.self] }
        set { self[SettingsMenuHostKey.self] = newValue }
    }
}

private struct SettingsMenuHostModifier: ViewModifier {
    @StateObject private var state = SettingsMenuHostState()

    func body(content: Content) -> some View {
        content
            .environment(\.settingsMenuHost, state)
            .coordinateSpace(.named(SettingsMenuHostState.coordinateSpace))
            .background(SettingsMenuGround(host: state, place: \.home))
            .overlay(alignment: .topLeading) {
                SettingsMenuLayer(host: state)
            }
            #if DEBUG
            .onGeometryChange(for: CGSize.self) { $0.size } action: { state.debugSize = $0 }
            #endif
            .onDisappear {
                state.dismiss()
            }
    }
}

extension View {
    /// Gives the settings menus inside this view a place to open, bounded by this view.
    func settingsMenuHost() -> some View {
        modifier(SettingsMenuHostModifier())
    }
}

/// Tells the host where what lies above this is.
private struct SettingsMenuGround: NSViewRepresentable {
    let host: SettingsMenuHostState
    let place: ReferenceWritableKeyPath<SettingsMenuHostState, NSView?>

    func makeNSView(context: Context) -> NSView {
        let view = Ground()
        host[keyPath: place] = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Ground: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private struct SettingsMenuLayer: View {
    @ObservedObject var host: SettingsMenuHostState

    var body: some View {
        GeometryReader { proxy in
            if let presentation = host.presentation {
                let bounds = CGRect(origin: .zero, size: proxy.size)
                    .insetBy(dx: SettingsMenuMetrics.margin, dy: SettingsMenuMetrics.margin)
                switch presentation.content {
                case .menu(let model):
                    let natural = SettingsMenuMetrics.size(for: model, minimumWidth: presentation.minimumWidth)
                    let height = min(natural.height, SettingsMenuMetrics.maximumHeight)
                    let first = place(presentation, CGSize(width: natural.width, height: height), in: bounds)
                    let scrolls = first.frame.height < natural.height
                    // A list that scrolls gets room for its scroll bar beside the rows.
                    let placement = scrolls
                        ? place(presentation, CGSize(width: natural.width + SettingsMenuMetrics.scrollGutter, height: height), in: bounds)
                        : first
                    SettingsMenuPanel(model: model, size: placement.frame.size, scrolls: scrolls) { host.isPointerInside = $0 }
                        .background(SettingsMenuGround(host: host, place: \.surface))
                        .offset(x: placement.frame.minX, y: placement.frame.minY)
                        .id(presentation.id)
                        #if DEBUG
                        .onAppear {
                            host.didPlace(placement.frame, in: bounds)
                        }
                        #endif
                case .card(let card, let size):
                    let placement = place(presentation, size, in: bounds)
                    card
                        .frame(width: placement.frame.width, height: placement.frame.height, alignment: .topLeading)
                        .modifier(SettingsMenuSurface())
                        .onHover { host.isPointerInside = $0 }
                        .background(SettingsMenuGround(host: host, place: \.surface))
                        .offset(x: placement.frame.minX, y: placement.frame.minY)
                        .id(presentation.id)
                        #if DEBUG
                        .onAppear {
                            host.didPlace(placement.frame, in: bounds)
                        }
                        #endif
                }
            }
        }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    private func place(_ presentation: SettingsMenuHostState.Presentation, _ content: CGSize, in bounds: CGRect) -> SettingsMenuLayout.Placement {
        SettingsMenuLayout.place(
            anchor: presentation.anchor,
            content: content,
            bounds: bounds,
            gap: SettingsMenuMetrics.gap,
            alignment: presentation.alignment,
            offset: presentation.offset
        )
    }
}
