// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Custom controls for the Settings window: glass floating panel, dropdown menu (neutral gray highlight instead of the system blue menu),
// and a Raycast-style shortcut recorder.

import AppKit
import Combine
import ObjectiveC
import SwiftUI

/// Records the NSView behind a SwiftUI view, used to position the floating panel.
final class SettingsAnchorBox {
    weak var view: NSView?
}

struct SettingsAnchorReader: NSViewRepresentable {
    let box: SettingsAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

// MARK: - Popover shape

/// Shape of the arrowless dropdown, following Raycast 2.6:
/// - The bubble's content area is inset by anchorSize (about 13pt) on all sides, but the default shape is drawn inside that ring, leaving a lot of empty space and letting the top edge cover the button;
/// - Replaces the private `NSPopoverFrame._copyFrameMaskPathInRect:` so the shape hugs the content area, with an 18pt corner radius;
/// - Also replaces `_cornerRadius` (the system returns 0 for automatic) so the glass edge matches the mask.
/// Only applies to bubbles with an associated corner radius; arrowed bubbles keep the system default.
enum SettingsPopoverAppearance {
    static let menuCornerRadius: CGFloat = 18

    nonisolated(unsafe) private static var radiusKey: UInt8 = 0
    private static var isInstalled = false

    static func setCornerRadius(_ radius: CGFloat, for popover: NSPopover) {
        objc_setAssociatedObject(popover, &radiusKey, NSNumber(value: Double(radius)), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private static func customRadius(forFrame frame: AnyObject) -> CGFloat? {
        let popoverSelector = NSSelectorFromString("_popover")
        guard let window = (frame as? NSView)?.window,
              window.responds(to: popoverSelector),
              let popover = window.perform(popoverSelector)?.takeUnretainedValue() as? NSPopover,
              let radius = objc_getAssociatedObject(popover, &radiusKey) as? NSNumber else { return nil }
        return CGFloat(radius.doubleValue)
    }

    static func installIfNeeded() {
        guard !isInstalled else { return }
        isInstalled = true
        guard let frameClass = NSClassFromString("NSPopoverFrame") else { return }

        let radiusSelector = NSSelectorFromString("_cornerRadius")
        if let method = class_getInstanceMethod(frameClass, radiusSelector),
           String(cString: method_getTypeEncoding(method)!).hasPrefix("d") {
            typealias RadiusFunction = @convention(c) (AnyObject, Selector) -> Double
            let original = unsafeBitCast(method_getImplementation(method), to: RadiusFunction.self)
            let replacement: @convention(block) (AnyObject) -> Double = { frame in
                if let radius = customRadius(forFrame: frame) { return Double(radius) }
                return original(frame, radiusSelector)
            }
            method_setImplementation(method, imp_implementationWithBlock(replacement))
        }

        // Arrow is hidden: no longer reserve anchorSize margins for it, so the window and glass hug the content directly.
        // NSPopover (window position/size), the bubble window and NSPopoverFrame (content area) all read anchorSize.
        let anchorSelector = NSSelectorFromString("anchorSize")
        typealias AnchorFunction = @convention(c) (AnyObject, Selector) -> CGSize
        func zeroAnchor(on cls: AnyClass, when isCustom: @escaping (AnyObject) -> Bool) {
            guard let method = class_getInstanceMethod(cls, anchorSelector),
                  String(cString: method_getTypeEncoding(method)!).hasPrefix("{CGSize") else { return }
            let original = unsafeBitCast(method_getImplementation(method), to: AnchorFunction.self)
            let replacement: @convention(block) (AnyObject) -> CGSize = { object in
                isCustom(object) ? .zero : original(object, anchorSelector)
            }
            method_setImplementation(method, imp_implementationWithBlock(replacement))
        }
        zeroAnchor(on: frameClass) { customRadius(forFrame: $0) != nil }
        zeroAnchor(on: NSPopover.self) { objc_getAssociatedObject($0, &radiusKey) != nil }
        if let windowClass = NSClassFromString("_NSPopoverWindow") {
            let popoverSelector = NSSelectorFromString("_popover")
            zeroAnchor(on: windowClass) { window in
                guard (window as AnyObject).responds(to: popoverSelector),
                      let popover = (window as AnyObject).perform(popoverSelector)?.takeUnretainedValue() else { return false }
                return objc_getAssociatedObject(popover, &radiusKey) != nil
            }
        }

        let maskSelector = NSSelectorFromString("_copyFrameMaskPathInRect:")
        if let method = class_getInstanceMethod(frameClass, maskSelector),
           String(cString: method_getTypeEncoding(method)!).hasPrefix("^{CGPath") {
            typealias MaskFunction = @convention(c) (AnyObject, Selector, CGRect) -> Unmanaged<CGPath>?
            let original = unsafeBitCast(method_getImplementation(method), to: MaskFunction.self)
            let replacement: @convention(block) (AnyObject, CGRect) -> Unmanaged<CGPath>? = { frame, rect in
                guard let radius = customRadius(forFrame: frame) else { return original(frame, maskSelector, rect) }
                let anchorHeight = ((frame as? NSObject)?.value(forKey: "anchorSize") as? NSValue)?.sizeValue.height ?? 13
                let body = rect.insetBy(dx: anchorHeight, dy: anchorHeight)
                let path = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)
                return Unmanaged.passRetained(path)
            }
            method_setImplementation(method, imp_implementationWithBlock(replacement))
        }
    }
}

// MARK: - Floating popover

/// Popovers all use the native NSPopover (Liquid Glass on macOS 26+, and it does not make the Settings window inactive).
/// Dropdown menus hide the arrow via `shouldHideAnchor` (same approach as Raycast).
final class SettingsPopoverController: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?
    private var onDismiss: (() -> Void)?
    private var keyMonitor: Any?

    var isPresented: Bool { popover?.isShown == true }

    /// - Parameters:
    ///   - leadingInset: offset of the popover's left edge from the anchor's left edge (aligns list text with button text)
    ///   - keyHandler: receives key presses first while open; returning true means handled.
    func present<Content: View>(
        anchor: NSView,
        size: NSSize,
        leadingInset: CGFloat = 0,
        hidesArrow: Bool = true,
        keyHandler: ((NSEvent) -> Bool)? = nil,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        dismiss()
        guard anchor.window != nil else { return }

        // On macOS 26+ the bubble content gets safe-area insets, adding an extra ring of padding inside the glass; the content manages its own insets
        let hosting = NSHostingController(rootView: content().frame(width: size.width, height: size.height).ignoresSafeArea())
        hosting.sizingOptions = []
        hosting.preferredContentSize = size
        let popover = NSPopover()
        popover.contentViewController = hosting
        popover.contentSize = size
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.delegate = self
        if hidesArrow {
            SettingsPopoverAppearance.installIfNeeded()
            SettingsPopoverAppearance.setCornerRadius(SettingsPopoverAppearance.menuCornerRadius, for: popover)
        }
        let hideAnchorSelector = NSSelectorFromString("setShouldHideAnchor:")
        if hidesArrow, popover.responds(to: hideAnchorSelector) {
            popover.setValue(true, forKey: "shouldHideAnchor")
        }

        // NSPopover centers on the midpoint of the positioning rect: put a narrow rect on the desired center line in the window content view to get left alignment
        guard let container = anchor.window?.contentView else { return }
        let anchorRect = anchor.convert(anchor.bounds, to: container)
        let centerX = min(max(anchorRect.minX + leadingInset + size.width / 2, container.bounds.minX + 1), container.bounds.maxX - 1)
        var positioningRect = NSRect(x: centerX - 1, y: anchorRect.minY, width: 2, height: anchorRect.height)
        if hidesArrow {
            // Keep the visible shape about 8pt below the button's bottom edge (same as Raycast)
            let extra: CGFloat = 7
            positioningRect.size.height += extra
            if !container.isFlipped { positioningRect.origin.y -= extra }
        }
        popover.show(relativeTo: positioningRect, of: container, preferredEdge: container.isFlipped ? .maxY : .minY)
        if popover.contentSize != size {
            popover.contentSize = size
        }

        self.popover = popover
        self.onDismiss = onDismiss
        if let keyHandler {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                keyHandler(event) ? nil : event
            }
        }
    }

    func dismiss() {
        popover?.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        popover = nil
        let callback = onDismiss
        onDismiss = nil
        callback?()
    }
}

// MARK: - Dropdown

final class SettingsDropdownModel: ObservableObject {
    let titles: [String]
    let selectedIndex: Int?
    let allowsSearch: Bool
    @Published var query = "" {
        didSet { highlighted = filtered.first }
    }
    @Published var highlighted: Int?
    var onSelect: (Int) -> Void = { _ in }
    var onCancel: () -> Void = {}

    init(titles: [String], selectedIndex: Int?, allowsSearch: Bool) {
        self.titles = titles
        self.selectedIndex = selectedIndex
        self.allowsSearch = allowsSearch
        self.highlighted = selectedIndex ?? (titles.isEmpty ? nil : 0)
    }

    var filtered: [Int] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(titles.indices) }
        return titles.indices.filter { titles[$0].localizedCaseInsensitiveContains(trimmed) }
    }

    func move(_ delta: Int) {
        let items = filtered
        guard !items.isEmpty else { return }
        let current = highlighted.flatMap { items.firstIndex(of: $0) } ?? (delta > 0 ? -1 : items.count)
        highlighted = items[min(max(current + delta, 0), items.count - 1)]
    }

    func commit() {
        guard let highlighted, filtered.contains(highlighted) else { return }
        onSelect(highlighted)
    }

    /// The popover does not take focus; key presses are forwarded here by the Settings window's local monitor.
    func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 125: move(1)
        case 126: move(-1)
        case 36, 76: commit()
        case 53: onCancel()
        case 51 where allowsSearch:
            if !query.isEmpty { query.removeLast() }
        default:
            let modifiers = event.modifierFlags.intersection([.command, .control, .option])
            guard allowsSearch, modifiers.isEmpty,
                  let characters = event.characters, !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                // Swallow other regular keys while open, so they do not reach the text field behind
                return modifiers.isEmpty
            }
            query += characters
        }
        return true
    }
}

enum SettingsDropdownMetrics {
    static let rowHeight: CGFloat = 34
    static let rowSpacing: CGFloat = 2
    static let listPadding: CGFloat = 6
    static let rowHorizontalPadding: CGFloat = 12
    static let fontSize: CGFloat = 14
    static let searchHeight: CGFloat = 40
    static let maxListHeight: CGFloat = 300

    static func listHeight(rows: Int) -> CGFloat {
        let natural = CGFloat(rows) * rowHeight + CGFloat(max(rows - 1, 0)) * rowSpacing + listPadding * 2
        return min(natural, maxListHeight)
    }
}

struct SettingsDropdownList: View {
    @ObservedObject var model: SettingsDropdownModel
    let listHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            if model.allowsSearch {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(SettingsColors.textTertiary)
                    Text(model.query.isEmpty ? NSLocalizedString("搜索", comment: "Settings dropdown search placeholder") : model.query)
                        .font(.system(size: SettingsDropdownMetrics.fontSize))
                        .foregroundStyle(model.query.isEmpty ? SettingsColors.textTertiary : SettingsColors.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, SettingsDropdownMetrics.listPadding + SettingsDropdownMetrics.rowHorizontalPadding)
                .frame(height: SettingsDropdownMetrics.searchHeight)
                Rectangle()
                    .fill(SettingsColors.divider)
                    .frame(height: 1)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: SettingsDropdownMetrics.rowSpacing) {
                        ForEach(model.filtered, id: \.self) { index in
                            row(index)
                                .id(index)
                        }
                    }
                    .padding(SettingsDropdownMetrics.listPadding)
                }
                .scrollIndicators(.never)
                .frame(height: listHeight)
                .onAppear {
                    if let selected = model.selectedIndex {
                        proxy.scrollTo(selected, anchor: .center)
                    }
                }
                .onChange(of: model.highlighted) { _, index in
                    guard let index else { return }
                    proxy.scrollTo(index, anchor: nil)
                }
            }

            Spacer(minLength: 0)
        }
    }

    private func row(_ index: Int) -> some View {
        Button {
            model.onSelect(index)
        } label: {
            HStack(spacing: 8) {
                Text(model.titles[index])
                    .font(.system(size: SettingsDropdownMetrics.fontSize))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if index == model.selectedIndex {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SettingsColors.textPrimary)
                }
            }
            .padding(.horizontal, SettingsDropdownMetrics.rowHorizontalPadding)
            .frame(height: SettingsDropdownMetrics.rowHeight)
            .background {
                // Concentric with the shape: 18 - 6
                RoundedRectangle(cornerRadius: SettingsPopoverAppearance.menuCornerRadius - SettingsDropdownMetrics.listPadding, style: .continuous)
                    .fill(model.highlighted == index ? SettingsColors.sidebarSelected : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                model.highlighted = index
            }
        }
    }
}

/// Borderless menu picker: current value + up/down arrows; opens a glass popover list with gray highlight (not the system blue menu).
struct SettingsMenuPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [(T, String)]
    var unlistedSelectionTitle: String? = nil
    @State private var anchor = SettingsAnchorBox()
    @State private var controller = SettingsPopoverController()
    @State private var isOpen = false

    private var selectedTitle: String {
        options.first(where: { $0.0 == selection })?.1 ?? unlistedSelectionTitle ?? ""
    }

    var body: some View {
        Button {
            toggle()
        } label: {
            HStack(spacing: 5) {
                Text(selectedTitle)
                    .font(.system(size: SettingsMetrics.titleFontSize))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(SettingsQuietButtonStyle(isActive: isOpen))
        .background(SettingsAnchorReader(box: anchor))
        .fixedSize()
        .accessibilityValue(selectedTitle)
        .onDisappear {
            controller.dismiss()
        }
    }

    private func toggle() {
        if controller.isPresented {
            controller.dismiss()
            return
        }
        guard let view = anchor.view else { return }

        let titles = options.map(\.1)
        let allowsSearch = titles.count > 8
        let model = SettingsDropdownModel(
            titles: titles,
            selectedIndex: options.firstIndex { $0.0 == selection },
            allowsSearch: allowsSearch
        )
        let listHeight = SettingsDropdownMetrics.listHeight(rows: titles.count)
        let height = listHeight + (allowsSearch ? SettingsDropdownMetrics.searchHeight + 1 : 0)
        let textWidth = titles
            .map { ($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: SettingsDropdownMetrics.fontSize)]).width }
            .max() ?? 0
        let width = min(max(textWidth + 72, view.bounds.width + 24, 200), 360)

        let binding = $selection
        let controller = controller
        model.onSelect = { index in
            binding.wrappedValue = options[index].0
            controller.dismiss()
        }
        model.onCancel = {
            controller.dismiss()
        }

        isOpen = true
        // Popover row text aligns left with button text: button inset 8 - (list inset 6 + row inset 12)
        controller.present(
            anchor: view,
            size: NSSize(width: width, height: height),
            leadingInset: 8 - SettingsDropdownMetrics.listPadding - SettingsDropdownMetrics.rowHorizontalPadding,
            keyHandler: { model.handleKey($0) },
            onDismiss: { isOpen = false }
        ) {
            SettingsDropdownList(model: model, listHeight: listHeight)
        }
    }
}

// MARK: - Shortcut field

enum SettingsKeySymbols {
    /// Apple standard order: ⌃ ⌥ ⇧ ⌘
    static let modifierOrder: [(NSEvent.ModifierFlags, String)] = [
        (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")
    ]

    static func symbols(modifiers: NSEvent.ModifierFlags, key: String) -> [String] {
        modifierOrder.compactMap { modifiers.contains($0.0) ? $0.1 : nil } + (key.isEmpty ? [] : [key])
    }
}

/// Keycap (Raycast-style light gray solid)
struct SettingsKeycap: View {
    let symbol: String
    var size: CGFloat = 13

    var body: some View {
        Text(symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(SettingsColors.textPrimary)
            .padding(.horizontal, size * 0.6)
            .frame(minWidth: size * 2.3, minHeight: size * 2)
            .background {
                RoundedRectangle(cornerRadius: size * 0.42, style: .continuous)
                    .fill(Color(light: "E4E4E7", dark: "4A4A4F"))
                    .shadow(color: .black.opacity(0.10), radius: 0, y: 1)
            }
    }
}

/// Outlined small keycap, for Esc / ↵ in hint text
private struct SettingsKeyHint: View {
    let symbol: String

    var body: some View {
        Text(symbol)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(SettingsColors.textSecondary)
            .padding(.horizontal, 4)
            .frame(minWidth: 20, minHeight: 18)
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(SettingsColors.textTertiary, lineWidth: 1)
            }
    }
}

/// Raycast-style shortcut recorder: a gray capsule shows the current combination (e.g. "⌘ P"), with a separate square reset/clear button on the right;
/// while recording the capsule gets a darker outline and a native Liquid Glass bubble above shows the modifier keys held in real time.
/// Recording logic (key parsing, conflict checks, saving) is the caller's responsibility.
struct SettingsShortcutField: View {
    let modifiers: NSEvent.ModifierFlags
    let key: String
    let isRecording: Bool
    let placeholder: String
    /// Feature name shown at the bottom of the bubble
    var title: String = ""
    /// The right-hand button is hidden when nil
    let clearSystemImage: String?
    var clearDisabled = false
    let onStart: () -> Void
    let onCancel: () -> Void
    let onClear: () -> Void

    @State private var liveModifiers: NSEvent.ModifierFlags = []
    @State private var flagsMonitor: Any?
    @State private var isHovered = false

    private var isEmpty: Bool { key.isEmpty && modifiers.isEmpty }

    var body: some View {
        HStack(spacing: 6) {
            pill
            if let clearSystemImage, !isEmpty {
                SettingsIconButton(systemName: clearSystemImage, help: clearHelp, size: 28) {
                    onClear()
                }
                .disabled(clearDisabled || isRecording)
                .opacity(clearDisabled ? 0.4 : 1)
            }
        }
        .onChange(of: isRecording) { _, recording in
            if recording { startMonitoringModifiers() } else { stopMonitoringModifiers() }
        }
        .onDisappear {
            stopMonitoringModifiers()
        }
    }

    private var clearHelp: String {
        clearSystemImage == "arrow.counterclockwise"
            ? NSLocalizedString("恢复默认", comment: "Restore default shortcut")
            : NSLocalizedString("清除", comment: "Clear shortcut")
    }

    private var pill: some View {
        Group {
            if isRecording, !liveModifiers.isEmpty {
                Text(SettingsKeySymbols.symbols(modifiers: liveModifiers, key: "").joined(separator: " "))
                    .foregroundStyle(SettingsColors.textPrimary)
            } else if isRecording, isEmpty {
                Text(NSLocalizedString("按下快捷键...", comment: "Press shortcut"))
                    .foregroundStyle(SettingsColors.textSecondary)
            } else if isEmpty {
                Text(placeholder)
                    .foregroundStyle(SettingsColors.textSecondary)
            } else {
                Text(SettingsKeySymbols.symbols(modifiers: modifiers, key: key).joined(separator: " "))
                    .foregroundStyle(SettingsColors.textPrimary)
            }
        }
        .font(.system(size: SettingsMetrics.titleFontSize, weight: .medium))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(minWidth: 72, minHeight: 28)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovered && !isRecording ? SettingsColors.sidebarSelected : SettingsColors.surfaceVariant)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(SettingsColors.textPrimary.opacity(isRecording ? 0.4 : 0), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            if !isRecording { onStart() }
        }
        .onHover { hovering in
            withAnimation(SettingsMotion.hover) { isHovered = hovering }
        }
        .animation(SettingsMotion.select, value: isRecording)
        .fixedSize()
        .popover(
            isPresented: Binding(
                get: { isRecording },
                set: { presented in
                    if !presented, isRecording { onCancel() }
                }
            ),
            arrowEdge: .top
        ) {
            SettingsShortcutPopover(
                keys: liveModifiers.isEmpty
                    ? SettingsKeySymbols.symbols(modifiers: modifiers, key: key)
                    : SettingsKeySymbols.symbols(modifiers: liveModifiers, key: ""),
                hasShortcut: !isEmpty,
                title: title
            )
        }
    }

    private func startMonitoringModifiers() {
        stopMonitoringModifiers()
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        let binding = $liveModifiers
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            binding.wrappedValue = event.modifierFlags.intersection(relevant)
            return event
        }
    }

    private func stopMonitoringModifiers() {
        if let flagsMonitor {
            NSEvent.removeMonitor(flagsMonitor)
        }
        flagsMonitor = nil
        liveModifiers = []
    }
}

/// Recording bubble content (following Raycast): hint on top, keycaps in the middle, feature name and Esc/↵ hint at the bottom.
private struct SettingsShortcutPopover: View {
    let keys: [String]
    let hasShortcut: Bool
    let title: String

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                if hasShortcut {
                    HStack(spacing: 4) {
                        Text(NSLocalizedString("按", comment: "Shortcut popover: text before the delete key"))
                        SettingsKeyHint(symbol: "⌫")
                        Text(NSLocalizedString("可删除", comment: "Shortcut popover: text after the delete key"))
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)
                }

                HStack(spacing: 6) {
                    if keys.isEmpty {
                        SettingsKeycap(symbol: "…")
                    } else {
                        ForEach(Array(keys.enumerated()), id: \.offset) { _, symbol in
                            SettingsKeycap(symbol: symbol)
                        }
                    }
                }

                Text(NSLocalizedString("按下快捷键...", comment: "Press shortcut"))
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textTertiary)
            }
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)

            Rectangle()
                .fill(SettingsColors.divider)
                .frame(height: 1)

            HStack(spacing: 6) {
                AppIconView(size: 15)
                Text(title.isEmpty ? "Deck" : title)
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(NSLocalizedString("关闭", comment: "Close"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsColors.textSecondary)
                SettingsKeyHint(symbol: "Esc")
                Text(NSLocalizedString("或", comment: "Shortcut popover: or"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsColors.textSecondary)
                SettingsKeyHint(symbol: "↵")
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
        }
        .frame(width: 300)
    }
}

/// Primary action button: neutral dark solid (black with white text in light mode, white with black text in dark mode), not system blue.
struct SettingsPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsPrimaryButtonBody(configuration: configuration)
    }

    private struct SettingsPrimaryButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: SettingsMetrics.titleFontSize, weight: .medium))
                .foregroundStyle(isEnabled ? Color(light: "FFFFFF", dark: "1C1C1E") : SettingsColors.textTertiary)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isEnabled ? Color(light: "1C1C1E", dark: "F2F2F7") : SettingsColors.surfaceVariant)
                }
                .opacity(configuration.isPressed ? 0.78 : 1)
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .animation(SettingsMotion.hover, value: configuration.isPressed)
        }
    }
}
