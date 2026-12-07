// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Menus in the settings window: pickers, "···" actions and add menus, and cards of information.
// A menu is drawn inside the view that hosts its button (`settingsMenuHost()`),
// on Liquid Glass where the system has it. It appears and goes away at once,
// is as wide as its longest line and never leaves the host's bounds.

import AppKit
import Combine
import SwiftUI

// MARK: - Entries

enum SettingsMenuIcon {
    case symbol(String)
    case image(NSImage)
    case asset(String)
}

struct SettingsMenuEntry {
    enum Kind {
        case item
        case header
        case separator
    }

    var kind: Kind
    var title: String
    var subtitle: String?
    var icon: SettingsMenuIcon?
    var isChecked = false
    var isEnabled = true
    var isDestructive = false
    /// Choosing the entry leaves the menu open, for menus that switch several options.
    var keepsMenuOpen = false
    var action: () -> Void = {}

    static func item(
        _ title: String,
        subtitle: String? = nil,
        icon: SettingsMenuIcon? = nil,
        isChecked: Bool = false,
        isEnabled: Bool = true,
        keepsMenuOpen: Bool = false,
        action: @escaping () -> Void
    ) -> SettingsMenuEntry {
        SettingsMenuEntry(
            kind: .item,
            title: title,
            subtitle: subtitle,
            icon: icon,
            isChecked: isChecked,
            isEnabled: isEnabled,
            keepsMenuOpen: keepsMenuOpen,
            action: action
        )
    }

    static func destructive(_ title: String, icon: SettingsMenuIcon? = nil, action: @escaping () -> Void) -> SettingsMenuEntry {
        SettingsMenuEntry(kind: .item, title: title, icon: icon, isDestructive: true, action: action)
    }

    static func header(_ title: String) -> SettingsMenuEntry {
        SettingsMenuEntry(kind: .header, title: title)
    }

    static var separator: SettingsMenuEntry {
        SettingsMenuEntry(kind: .separator, title: "")
    }

    var isSelectable: Bool {
        kind == .item && isEnabled
    }
}

// MARK: - Metrics

enum SettingsMenuMetrics {
    static let cornerRadius: CGFloat = 12
    static let padding: CGFloat = 5
    static let rowRadius: CGFloat = cornerRadius - padding
    static let rowHeight: CGFloat = 28
    static let rowWithSubtitleHeight: CGFloat = 40
    static let headerHeight: CGFloat = 24
    static let separatorHeight: CGFloat = 9
    static let rowHorizontalPadding: CGFloat = 9
    static let iconSize: CGFloat = 16
    static let iconSpacing: CGFloat = 8
    static let checkWidth: CGFloat = 12
    static let checkSpacing: CGFloat = 10
    /// The search field floats over the top of the list, inset like the rows so its corners
    /// follow the menu's.
    static let searchFieldHeight: CGFloat = 30
    static var searchFieldRadius: CGFloat { cornerRadius - padding }
    /// Between the search field and the first row.
    static let searchGap: CGFloat = 4
    /// Room for the scroll bar beside the rows of a list that scrolls.
    static let scrollGutter: CGFloat = 10
    static let fontSize: CGFloat = 13
    static let subtitleFontSize: CGFloat = 11
    static let headerFontSize: CGFloat = 11
    /// A longer menu scrolls even where the window has room for more.
    static let maximumHeight: CGFloat = 480
    static let minimumWidth: CGFloat = 96
    /// Space between the button and the menu, and between the menu and the edge of its host.
    static let gap: CGFloat = 4
    static let margin: CGFloat = 8
    /// From the edge of a row to its text.
    static var textInset: CGFloat { padding + rowHorizontalPadding }

    static func height(of entry: SettingsMenuEntry) -> CGFloat {
        switch entry.kind {
        case .item:
            return entry.subtitle == nil ? rowHeight : rowWithSubtitleHeight
        case .header:
            return headerHeight
        case .separator:
            return separatorHeight
        }
    }

    /// The size the menu would take to show every entry.
    @MainActor
    static func size(for model: SettingsMenuModel, minimumWidth extra: CGFloat) -> CGSize {
        let titleFont = NSFont.systemFont(ofSize: fontSize)
        let subtitleFont = NSFont.systemFont(ofSize: subtitleFontSize)
        let headerFont = NSFont.systemFont(ofSize: headerFontSize, weight: .semibold)

        func width(_ text: String, _ font: NSFont) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }

        var widest: CGFloat = 0
        for entry in model.entries {
            switch entry.kind {
            case .item:
                var row = max(width(entry.title, titleFont), entry.subtitle.map { width($0, subtitleFont) } ?? 0)
                if model.hasIcons { row += iconSize + iconSpacing }
                // One gap before the check column, plus its own leading padding (see the row view).
                if model.showsChecks { row += checkSpacing + checkWidth }
                widest = max(widest, row + rowHorizontalPadding * 2)
            case .header:
                widest = max(widest, width(entry.title, headerFont) + rowHorizontalPadding * 2)
            case .separator:
                break
            }
        }
        if model.searchable {
            let caret: CGFloat = 4
            widest = max(widest, width(SettingsMenuModel.searchPlaceholder, titleFont) + caret + iconSize + iconSpacing + rowHorizontalPadding * 2)
        }
        // SwiftUI draws text a little wider than AppKit measures it.
        let contentWidth = widest + padding * 2 + 8
        let listHeight = model.entries.reduce(CGFloat(0)) { $0 + height(of: $1) } + padding * 2
        let searchHeight = model.searchable ? searchFieldHeight + searchGap : 0
        return CGSize(width: max(contentWidth, minimumWidth, extra), height: listHeight + searchHeight)
    }
}

// MARK: - Model

@MainActor
final class SettingsMenuModel: ObservableObject {
    static let searchPlaceholder = NSLocalizedString("搜索", comment: "Settings menu: search placeholder")

    @Published private(set) var entries: [SettingsMenuEntry]
    let searchable: Bool
    let showsChecks: Bool
    let hasIcons: Bool
    @Published var query = "" {
        didSet {
            highlighted = visibleIndices.first { entries[$0].isSelectable }
            scrollTarget = highlighted
        }
    }
    @Published var highlighted: Int?
    /// Set by keys only, so the list follows the keyboard and never the pointer.
    @Published var scrollTarget: Int?
    var dismiss: () -> Void = {}

    init(entries: [SettingsMenuEntry], searchable: Bool? = nil) {
        self.entries = entries
        let items = entries.filter { $0.kind == .item }
        self.searchable = searchable ?? (items.count > 8)
        self.showsChecks = items.contains { $0.isChecked || $0.keepsMenuOpen }
        self.hasIcons = items.contains { $0.icon != nil }
        let start = entries.firstIndex { $0.isChecked && $0.isSelectable } ?? entries.firstIndex { $0.isSelectable }
        self.highlighted = start
        self.scrollTarget = start
    }

    var visibleIndices: [Int] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return Array(entries.indices) }
        return entries.indices.filter { index in
            let entry = entries[index]
            guard entry.kind == .item else { return false }
            let text = (entry.title + " " + (entry.subtitle ?? "")).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    func choose(_ index: Int) {
        guard entries.indices.contains(index), entries[index].isSelectable else { return }
        let entry = entries[index]
        if entry.keepsMenuOpen {
            entries[index].isChecked.toggle()
            entry.action()
        } else {
            dismiss()
            entry.action()
        }
    }

    func move(_ delta: Int) {
        let selectable = visibleIndices.filter { entries[$0].isSelectable }
        guard !selectable.isEmpty else { return }
        let current = highlighted.flatMap { selectable.firstIndex(of: $0) } ?? (delta > 0 ? -1 : selectable.count)
        highlighted = selectable[min(max(current + delta, 0), selectable.count - 1)]
        scrollTarget = highlighted
    }

    /// Keys reach the menu through the host's monitor: the settings window keeps the keyboard.
    func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else {
            dismiss()
            return false
        }
        switch event.keyCode {
        case 125:
            move(1)
        case 126:
            move(-1)
        case 36, 76:
            if let highlighted { choose(highlighted) }
        case 49 where !searchable:
            if let highlighted { choose(highlighted) }
        case 53, 48:
            dismiss()
        case 51:
            if searchable, !query.isEmpty { query.removeLast() }
        default:
            guard let characters = event.characters, !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else {
                return true
            }
            if searchable {
                query += characters
            } else {
                jump(to: characters)
            }
        }
        return true
    }

    private func jump(to prefix: String) {
        let lowered = prefix.lowercased()
        let order = entries.indices.filter { entries[$0].isSelectable }
        let start = (highlighted.flatMap { order.firstIndex(of: $0) } ?? -1) + 1
        let rotated = Array(order[min(start, order.count)...] + order[..<min(start, order.count)])
        if let next = rotated.first(where: { entries[$0].title.lowercased().hasPrefix(lowered) }) {
            highlighted = next
            scrollTarget = next
        }
    }
}

// MARK: - Host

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

    private weak var window: NSWindow?
    private var monitors: [Any] = []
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

    private func present(_ newPresentation: Presentation) {
        presentation = newPresentation
        window = NSApp.keyWindow
        installMonitors()
    }

    func dismiss() {
        guard presentation != nil else { return }
        removeMonitors()
        presentation = nil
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
            if event.window !== self.window || !self.isPointerInside {
                self.pointerDismissal = (presentation.owner, ProcessInfo.processInfo.systemUptime)
                self.dismiss()
            }
            return event
        }) {
            monitors.append(monitor)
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

// MARK: - Panel

private struct SettingsMenuPanel: View {
    @ObservedObject var model: SettingsMenuModel
    let size: CGSize
    let scrolls: Bool
    let onHover: (Bool) -> Void

    var body: some View {
        list
            .frame(width: size.width, height: size.height, alignment: .top)
            .modifier(SettingsMenuSurface())
            .onHover(perform: onHover)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
    }

    /// Floats over the list: rows scroll on under it.
    private var searchField: some View {
        let shape = RoundedRectangle(cornerRadius: SettingsMenuMetrics.searchFieldRadius, style: .continuous)
        return HStack(spacing: SettingsMenuMetrics.iconSpacing) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SettingsColors.textSecondary)
                .frame(width: SettingsMenuMetrics.iconSize)
            HStack(spacing: 1) {
                if model.query.isEmpty {
                    SettingsMenuCaret()
                    Text(SettingsMenuModel.searchPlaceholder)
                        .foregroundStyle(SettingsColors.textTertiary)
                } else {
                    Text(model.query)
                        .foregroundStyle(SettingsColors.textPrimary)
                    SettingsMenuCaret()
                }
            }
            .font(.system(size: SettingsMenuMetrics.fontSize))
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SettingsMenuMetrics.rowHorizontalPadding)
        .frame(height: SettingsMenuMetrics.searchFieldHeight)
        .background {
            shape.fill(.regularMaterial)
            shape.strokeBorder(SettingsColors.menuHairline, lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
        .padding([.horizontal, .top], SettingsMenuMetrics.padding)
        .padding(.bottom, SettingsMenuMetrics.searchGap)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    let visible = model.visibleIndices
                    if visible.isEmpty {
                        Text(NSLocalizedString("没有结果", comment: "Settings menu: no matching entries"))
                            .font(.system(size: SettingsMenuMetrics.fontSize))
                            .foregroundStyle(SettingsColors.textTertiary)
                            .frame(maxWidth: .infinity, minHeight: SettingsMenuMetrics.rowHeight)
                    }
                    ForEach(visible, id: \.self) { index in
                        row(index)
                            .id(index)
                    }
                }
                .padding(.leading, SettingsMenuMetrics.padding)
                .padding(.trailing, SettingsMenuMetrics.padding + (scrolls ? SettingsMenuMetrics.scrollGutter : 0))
                .padding(.top, model.searchable ? 0 : SettingsMenuMetrics.padding)
                .padding(.bottom, SettingsMenuMetrics.padding)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.searchable { searchField }
            }
            .scrollDisabled(!scrolls)
            .scrollIndicators(scrolls ? .automatic : .never)
            .onAppear {
                if scrolls, let target = model.scrollTarget {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
            .onChange(of: model.scrollTarget) { _, target in
                if let target { proxy.scrollTo(target) }
            }
        }
    }

    @ViewBuilder
    private func row(_ index: Int) -> some View {
        let entry = model.entries[index]
        switch entry.kind {
        case .separator:
            Rectangle()
                .fill(SettingsColors.divider)
                .frame(height: 1)
                .padding(.horizontal, SettingsMenuMetrics.rowHorizontalPadding)
                .frame(height: SettingsMenuMetrics.separatorHeight)
        case .header:
            Text(entry.title)
                .font(.system(size: SettingsMenuMetrics.headerFontSize, weight: .semibold))
                .foregroundStyle(SettingsColors.textTertiary)
                .lineLimit(1)
                .padding(.horizontal, SettingsMenuMetrics.rowHorizontalPadding)
                .padding(.bottom, 3)
                .frame(maxWidth: .infinity, alignment: .bottomLeading)
                .frame(height: SettingsMenuMetrics.headerHeight, alignment: .bottomLeading)
        case .item:
            SettingsMenuRow(entry: entry, model: model, index: index)
        }
    }
}

private struct SettingsMenuRow: View {
    let entry: SettingsMenuEntry
    @ObservedObject var model: SettingsMenuModel
    let index: Int

    var body: some View {
        let highlighted = model.highlighted == index && entry.isEnabled
        HStack(spacing: SettingsMenuMetrics.iconSpacing) {
            if model.hasIcons {
                SettingsMenuIconView(icon: entry.icon, isDestructive: entry.isDestructive)
                    .frame(width: SettingsMenuMetrics.iconSize, height: SettingsMenuMetrics.iconSize)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title)
                    .font(.system(size: SettingsMenuMetrics.fontSize))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                if let subtitle = entry.subtitle {
                    Text(subtitle)
                        .font(.system(size: SettingsMenuMetrics.subtitleFontSize))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.showsChecks {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .frame(width: SettingsMenuMetrics.checkWidth)
                    .opacity(entry.isChecked ? 1 : 0)
                    .padding(.leading, SettingsMenuMetrics.checkSpacing - SettingsMenuMetrics.iconSpacing)
            }
        }
        .padding(.horizontal, SettingsMenuMetrics.rowHorizontalPadding)
        .frame(height: SettingsMenuMetrics.height(of: entry))
        .background {
            RoundedRectangle(cornerRadius: SettingsMenuMetrics.rowRadius, style: .continuous)
                .fill(highlighted ? SettingsColors.menuHighlight : .clear)
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering, entry.isSelectable { model.highlighted = index }
        }
        .onTapGesture {
            model.choose(index)
        }
        .opacity(entry.isEnabled ? 1 : 0.4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.subtitle.map { entry.title + ", " + $0 } ?? entry.title)
        .accessibilityAddTraits(entry.isChecked ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.choose(index) }
    }

    private var titleColor: Color {
        if entry.isDestructive { return Color(nsColor: .systemRed) }
        return SettingsColors.textPrimary
    }
}

private struct SettingsMenuIconView: View {
    let icon: SettingsMenuIcon?
    var isDestructive = false

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isDestructive ? Color(nsColor: .systemRed) : SettingsColors.textSecondary)
        case .image(let image):
            Image(nsImage: image)
                .resizable()
                .renderingMode(image.isTemplate ? .template : .original)
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(SettingsColors.textPrimary)
        case .asset(let name):
            Image(name)
                .resizable()
                .renderingMode(.template)
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(SettingsColors.textPrimary)
        case nil:
            Color.clear
        }
    }
}

/// The insertion point of the search field: the settings window keeps the keyboard,
/// so the field draws its own, blinking like the system's.
private struct SettingsMenuCaret: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let visible = Int(context.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(SettingsColors.textPrimary)
                .frame(width: 2, height: 16)
                .opacity(visible ? 1 : 0)
        }
        .accessibilityHidden(true)
    }
}

/// Liquid Glass on macOS 26 and later; a menu material with a hairline before that.
private struct SettingsMenuSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: SettingsMenuMetrics.cornerRadius, style: .continuous)
        content
            .clipShape(shape)
            .background {
                if #available(macOS 26.0, *), !reduceTransparency {
                    // A veil over the glass keeps what lies under the menu from showing through its text.
                    Color.clear
                        .glassEffect(.regular, in: shape)
                        .overlay(shape.fill(SettingsColors.menuVeil))
                } else {
                    shape
                        .fill(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.regularMaterial))
                        .overlay(shape.strokeBorder(SettingsColors.menuHairline, lineWidth: 0.5))
                }
            }
            .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }
}

// MARK: - Triggers

/// Turns its label into the button of a settings menu. `label` is told whether the menu is open.
struct SettingsMenuTrigger<Label: View>: View {
    var alignment: SettingsMenuLayout.Alignment = .leading
    /// Moves the menu so its text lines up with the label's text (see `SettingsMenuMetrics.textInset`).
    var offset: CGFloat = 0
    var minimumWidth: CGFloat = 0
    /// The menu is at least as wide as the label.
    var matchesWidth = false
    var searchable: Bool?
    let entries: () -> [SettingsMenuEntry]
    @ViewBuilder let label: (_ isOpen: Bool) -> Label

    @Environment(\.settingsMenuHost) private var host
    @Environment(\.isEnabled) private var isEnabled
    @State private var owner = UUID()
    @State private var frame = CGRect.zero

    var body: some View {
        SettingsMenuTriggerBody(host: host, owner: owner) { isOpen in
            Button {
                open()
            } label: {
                label(isOpen)
            }
            .buttonStyle(.plain)
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(SettingsMenuHostState.coordinateSpace))
        } action: { newFrame in
            frame = newFrame
            #if DEBUG
            host?.debugRegister(owner, frame: newFrame) { open() }
            #endif
        }
        .onDisappear {
            if host?.isOpen(owner) == true { host?.dismiss() }
            #if DEBUG
            host?.debugUnregister(owner)
            #endif
        }
    }

    private func open() {
        guard isEnabled else { return }
        guard let host else {
            assertionFailure("Settings menus need settingsMenuHost() on an enclosing view")
            return
        }
        host.toggle(
            owner: owner,
            anchor: frame,
            alignment: alignment,
            offset: offset,
            minimumWidth: max(minimumWidth, matchesWidth ? frame.width : 0),
            searchable: searchable,
            entries: entries()
        )
    }
}

/// Turns its label into a button that opens a card of information, placed and closed like a menu.
struct SettingsCardTrigger<Label: View, Card: View>: View {
    var alignment: SettingsMenuLayout.Alignment = .trailing
    let card: () -> Card
    @ViewBuilder let label: (_ isOpen: Bool) -> Label

    @Environment(\.settingsMenuHost) private var host
    @State private var owner = UUID()
    @State private var frame = CGRect.zero

    var body: some View {
        SettingsMenuTriggerBody(host: host, owner: owner) { isOpen in
            Button {
                open()
            } label: {
                label(isOpen)
            }
            .buttonStyle(.plain)
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(SettingsMenuHostState.coordinateSpace))
        } action: { newFrame in
            frame = newFrame
            #if DEBUG
            host?.debugRegister(owner, frame: newFrame) { open() }
            #endif
        }
        .onDisappear {
            if host?.isOpen(owner) == true { host?.dismiss() }
            #if DEBUG
            host?.debugUnregister(owner)
            #endif
        }
    }

    private func open() {
        guard let host else {
            assertionFailure("Settings cards need settingsMenuHost() on an enclosing view")
            return
        }
        host.toggleCard(owner: owner, anchor: frame, alignment: alignment, card: card())
    }
}

private struct SettingsMenuTriggerBody<Content: View>: View {
    let host: SettingsMenuHostState?
    let owner: UUID
    @ViewBuilder let content: (_ isOpen: Bool) -> Content

    var body: some View {
        if let host {
            SettingsMenuObservedTrigger(host: host, owner: owner, content: content)
        } else {
            content(false)
        }
    }
}

private struct SettingsMenuObservedTrigger<Content: View>: View {
    @ObservedObject var host: SettingsMenuHostState
    let owner: UUID
    @ViewBuilder let content: (_ isOpen: Bool) -> Content

    var body: some View {
        content(host.isOpen(owner))
    }
}

struct SettingsMenuOption<Value: Hashable> {
    var value: Value
    var title: String
    var subtitle: String?
    var icon: SettingsMenuIcon?
    /// A small title shown above this option, starting a group.
    var header: String?
    var isEnabled = true

    init(_ value: Value, _ title: String, subtitle: String? = nil, icon: SettingsMenuIcon? = nil, header: String? = nil, isEnabled: Bool = true) {
        self.value = value
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.header = header
        self.isEnabled = isEnabled
    }
}

enum SettingsMenuPickerStyle {
    /// The value and a chevron, with a plate only under the pointer.
    case plain
    /// A filled field, for pickers that stand on their own in a row.
    case field(minimumWidth: CGFloat)
}

/// Picks one value from a settings menu.
struct SettingsMenuPicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [SettingsMenuOption<Value>]
    var unlistedSelectionTitle: String?
    var style: SettingsMenuPickerStyle = .plain
    var placeholder: String?

    init(selection: Binding<Value>, options: [(Value, String)], unlistedSelectionTitle: String? = nil) {
        self._selection = selection
        self.options = options.map { SettingsMenuOption($0.0, $0.1) }
        self.unlistedSelectionTitle = unlistedSelectionTitle
    }

    init(
        selection: Binding<Value>,
        items: [SettingsMenuOption<Value>],
        style: SettingsMenuPickerStyle = .plain,
        unlistedSelectionTitle: String? = nil,
        placeholder: String? = nil
    ) {
        self._selection = selection
        self.options = items
        self.style = style
        self.unlistedSelectionTitle = unlistedSelectionTitle
        self.placeholder = placeholder
    }

    private var selected: SettingsMenuOption<Value>? {
        options.first { $0.value == selection }
    }

    private var title: String {
        selected?.title ?? unlistedSelectionTitle ?? placeholder ?? ""
    }

    var body: some View {
        switch style {
        case .plain:
            SettingsMenuTrigger(
                offset: SettingsQuietButtonStyle.horizontalPadding - SettingsMenuMetrics.textInset
                    - (hasIcons ? SettingsMenuMetrics.iconSize + SettingsMenuMetrics.iconSpacing : 0),
                entries: entries
            ) { isOpen in
                SettingsMenuPlainFace(icon: selected?.icon, title: title, isOpen: isOpen)
            }
            .fixedSize()
            .accessibilityValue(title)
        case .field(let minimumWidth):
            SettingsMenuTrigger(matchesWidth: true, entries: entries) { isOpen in
                SettingsMenuFieldFace(
                    icon: selected?.icon,
                    title: title,
                    isPlaceholder: selected == nil && unlistedSelectionTitle == nil,
                    isOpen: isOpen
                )
                .frame(minWidth: minimumWidth)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityValue(title)
        }
    }

    private var hasIcons: Bool {
        options.contains { $0.icon != nil }
    }

    private func entries() -> [SettingsMenuEntry] {
        var result: [SettingsMenuEntry] = []
        for option in options {
            if let header = option.header {
                if !result.isEmpty { result.append(.separator) }
                result.append(.header(header))
            }
            let binding = $selection
            result.append(.item(
                option.title,
                subtitle: option.subtitle,
                icon: option.icon,
                isChecked: option.value == selection,
                isEnabled: option.isEnabled
            ) {
                binding.wrappedValue = option.value
            })
        }
        return result
    }
}

private struct SettingsMenuPlainFace: View {
    let icon: SettingsMenuIcon?
    let title: String
    let isOpen: Bool
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 5) {
            if let icon {
                SettingsMenuIconView(icon: icon)
                    .frame(width: SettingsMenuMetrics.iconSize, height: SettingsMenuMetrics.iconSize)
                    .padding(.trailing, 2)
            }
            Text(title)
                .font(.system(size: SettingsMetrics.titleFontSize))
                .foregroundStyle(SettingsColors.textPrimary)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(SettingsColors.textSecondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, SettingsQuietButtonStyle.horizontalPadding)
        .frame(height: SettingsQuietButtonStyle.height)
        .background {
            RoundedRectangle(cornerRadius: SettingsQuietButtonStyle.cornerRadius, style: .continuous)
                .fill(isOpen ? SettingsColors.controlPressed : (isHovered && isEnabled ? SettingsColors.controlHover : .clear))
        }
        .contentShape(RoundedRectangle(cornerRadius: SettingsQuietButtonStyle.cornerRadius, style: .continuous))
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { isHovered = $0 }
    }
}

private struct SettingsMenuFieldFace: View {
    let icon: SettingsMenuIcon?
    let title: String
    let isPlaceholder: Bool
    let isOpen: Bool
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: SettingsMenuMetrics.iconSpacing) {
            if let icon {
                SettingsMenuIconView(icon: icon)
                    .frame(width: SettingsMenuMetrics.iconSize, height: SettingsMenuMetrics.iconSize)
            }
            Text(title)
                .font(.system(size: SettingsMetrics.titleFontSize))
                .foregroundStyle(isPlaceholder ? SettingsColors.textTertiary : SettingsColors.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(SettingsColors.textSecondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, SettingsMenuMetrics.rowHorizontalPadding)
        .frame(height: SettingsMetrics.controlHeight)
        .background {
            RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous)
                .fill(isOpen ? SettingsColors.controlPressed : (isHovered && isEnabled ? SettingsColors.controlHover : SettingsColors.surfaceVariant))
        }
        .contentShape(RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous))
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { isHovered = $0 }
    }
}

/// The "···" button at the end of a row; its menu hangs from its right edge.
struct SettingsMoreButton: View {
    var help = NSLocalizedString("更多", comment: "Settings: more actions button")
    let entries: () -> [SettingsMenuEntry]

    var body: some View {
        SettingsMenuTrigger(alignment: .trailing, entries: entries) { isOpen in
            SettingsMoreFace(isOpen: isOpen)
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct SettingsMoreFace: View {
    let isOpen: Bool
    @State private var isHovered = false

    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(SettingsColors.textSecondary)
            .frame(width: 28, height: 24)
            .background {
                RoundedRectangle(cornerRadius: SettingsQuietButtonStyle.cornerRadius, style: .continuous)
                    .fill(isOpen ? SettingsColors.controlPressed : (isHovered ? SettingsColors.controlHover : .clear))
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}
