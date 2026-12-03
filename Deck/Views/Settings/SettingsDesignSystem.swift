// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Design system for the settings window: colors, sizes, motion tokens and reusable row/group components.
// Visual reference is macOS 26 System Settings and Raycast: group titles outside the card, no icons in rows,
// neutral gray selection, and separate curves for spatial motion and color effects.

import AppKit
import SwiftUI

// MARK: - Colors

/// Semantic colors for the settings window. All are based on dynamic system colors or neutral colors with opacity,
/// so hierarchy stays consistent on glass sidebars, in light/dark mode and with increased contrast.
struct SettingsColors {
    /// Content area background (follows the window background)
    static var background: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    /// Group card base color
    static var surface: Color {
        Color(lightOpacity: 0.035, darkOpacity: 0.05)
    }

    /// Secondary containers inside cards (inputs, badges, etc.)
    static var surfaceVariant: Color {
        Color(lightOpacity: 0.06, darkOpacity: 0.08)
    }

    static var textPrimary: Color {
        Color(nsColor: .labelColor)
    }

    static var textSecondary: Color {
        Color(nsColor: .secondaryLabelColor)
    }

    static var textTertiary: Color {
        Color(nsColor: .tertiaryLabelColor)
    }

    static var divider: Color {
        Color(lightOpacity: 0.08, darkOpacity: 0.09)
    }

    /// Accent color: neutral (black in light mode, white in dark mode); the system blue is not used inside the settings window. Switches keep the system accent.
    static var accent: Color {
        Color(nsColor: .labelColor)
    }

    /// Solid accent button fill
    static var accentButton: Color {
        Color(light: "1C1C1E", dark: "F2F2F7")
    }

    /// Selected state for sidebar / search results: neutral gray rather than the system accent color
    static var sidebarSelected: Color {
        Color(lightOpacity: 0.085, darkOpacity: 0.11)
    }

    static var sidebarHover: Color {
        Color(lightOpacity: 0.045, darkOpacity: 0.06)
    }

    /// Brief highlight of the target row after a search jump
    static var searchFlash: Color {
        Color(lightOpacity: 0.09, darkOpacity: 0.12)
    }
}

/// Color extension for hex initialization with light/dark mode
extension Color {
    init(light: String, dark: String) {
        self.init(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(Color(hex: dark))
            } else {
                return NSColor(Color(hex: light))
            }
        }))
    }

    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }

    /// Neutral color: black overlay in light mode, white overlay in dark mode.
    init(lightOpacity: CGFloat, darkOpacity: CGFloat) {
        self.init(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor.white.withAlphaComponent(darkOpacity)
            } else {
                return NSColor.black.withAlphaComponent(lightOpacity)
            }
        }))
    }
}

nonisolated enum SettingsMetrics {
    static let sidebarWidth: CGFloat = 180
    static let sidebarRowHeight: CGFloat = 30
    static let sidebarRowRadius: CGFloat = 8
    static let sidebarIconSize: CGFloat = 20
    static let sidebarGroupGap: CGFloat = 14

    static let contentMaxWidth: CGFloat = 760
    static let contentHorizontalPadding: CGFloat = 20
    static let groupSpacing: CGFloat = 16
    static let sectionGap: CGFloat = 18

    static let groupRadius: CGFloat = 12
    static let rowHorizontalPadding: CGFloat = 16
    static let rowVerticalPadding: CGFloat = 10
    static let rowMinHeight: CGFloat = 44

    static let titleFontSize: CGFloat = 13
    static let subtitleFontSize: CGFloat = 11
    static let sectionTitleFontSize: CGFloat = 13
}

/// Motion tokens:
/// - Feedback / hover: short, no bounce (effects)
/// - Selection change: effects curve, 160ms
/// - In-screen repositioning (scroll to anchor): ease-in-out
enum SettingsMotion {
    static let hover = Animation.timingCurve(0.4, 1, 0.6, 1, duration: 0.10)
    static let select = Animation.timingCurve(0, 0.4, 0, 1, duration: 0.16)
    static let reposition = Animation.timingCurve(0.4, 0, 0, 1, duration: 0.34)
    static let flashIn = Animation.timingCurve(0, 0.4, 0, 1, duration: 0.16)
    static let flashOut = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.45)
}

// MARK: - Search anchors

/// Search jump: rows and group titles use their own title as the anchor,
/// so a same-named search index entry can locate them directly.
enum SettingsSearchAnchor {
    static func id(_ key: String) -> String {
        "settings-anchor:" + key
    }
}

private struct SettingsFlashAnchorKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct SettingsPageEmbeddedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Anchor currently flashing
    var settingsFlashAnchor: String? {
        get { self[SettingsFlashAnchorKey.self] }
        set { self[SettingsFlashAnchorKey.self] = newValue }
    }

    /// The page is embedded in another (merged) page, so it does not create its own scroll view
    var settingsPageEmbedded: Bool {
        get { self[SettingsPageEmbeddedKey.self] }
        set { self[SettingsPageEmbeddedKey.self] = newValue }
    }
}

private struct SettingsAnchorModifier: ViewModifier {
    let key: String
    var cornerRadius: CGFloat = 8
    @Environment(\.settingsFlashAnchor) private var flashAnchor

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(SettingsColors.searchFlash)
                    .opacity(flashAnchor == key ? 1 : 0)
                    .animation(flashAnchor == key ? SettingsMotion.flashIn : SettingsMotion.flashOut, value: flashAnchor == key)
                    .allowsHitTesting(false)
            }
            .id(SettingsSearchAnchor.id(key))
    }
}

extension View {
    /// Makes the view locatable by settings search and briefly highlighted after a jump.
    func settingsAnchor(_ key: String, cornerRadius: CGFloat = 8) -> some View {
        modifier(SettingsAnchorModifier(key: key, cornerRadius: cornerRadius))
    }
}

// MARK: - Page container

/// Scroll container for each settings page: uniform margins and max width, and handles scrolling/highlighting for search jumps.
/// When embedded in a merged page it returns the content directly.
struct SettingsScrollPage<Content: View>: View {
    @Environment(\.settingsPageEmbedded) private var embedded
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if embedded {
            content
        } else {
            SettingsScrollPageContainer {
                content
            }
        }
    }
}

private struct SettingsScrollPageContainer<Content: View>: View {
    @ObservedObject private var navigation = SettingsNavigationState.shared
    @Environment(\.settingsCurrentPageTab) private var pageTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flashAnchor: String?
    @State private var flashTask: Task<Void, Never>?
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
                    content
                }
                .environment(\.settingsPageEmbedded, true)
                .environment(\.settingsFlashAnchor, flashAnchor)
                .frame(maxWidth: SettingsMetrics.contentMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, SettingsMetrics.contentHorizontalPadding)
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
            .onAppear {
                consumePendingAnchor(proxy: proxy, delayed: true)
            }
            .onChange(of: navigation.pendingAnchor) { _, _ in
                consumePendingAnchor(proxy: proxy, delayed: false)
            }
            .onDisappear {
                flashTask?.cancel()
            }
        }
    }

    private func consumePendingAnchor(proxy: ScrollViewProxy, delayed: Bool) {
        guard let request = navigation.pendingAnchor,
              request.tab == (pageTab ?? navigation.selectedTab) else { return }
        navigation.pendingAnchor = nil

        flashTask?.cancel()
        flashTask = Task { @MainActor in
            // A newly appeared page waits one frame for layout before scrolling
            if delayed {
                try? await Task.sleep(for: .milliseconds(60))
            }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : SettingsMotion.reposition) {
                proxy.scrollTo(SettingsSearchAnchor.id(request.anchor), anchor: UnitPoint(x: 0.5, y: 0.3))
            }
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 0 : 280))
            guard !Task.isCancelled else { return }
            flashAnchor = request.anchor
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled else { return }
            flashAnchor = nil
        }
    }
}

// MARK: - Grouped containers

private struct SettingsCardContainsSectionsKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

nonisolated private struct SettingsIsSectionLayoutKey: LayoutValueKey {
    static let defaultValue = false
}

/// Vertical stack: groups (`SettingsSection`) get extra spacing between them, other content stays tight.
private struct SettingsCardStack: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width
        var height: CGFloat = 0
        var maxWidth: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            height += size.height + spacing(before: index, subviews: subviews)
            maxWidth = max(maxWidth, size.width)
        }
        return CGSize(width: width ?? maxWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (index, subview) in subviews.enumerated() {
            y += spacing(before: index, subviews: subviews)
            let proposed = ProposedViewSize(width: bounds.width, height: nil)
            let size = subview.sizeThatFits(proposed)
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: size.height))
            y += size.height
        }
    }

    private func spacing(before index: Int, subviews: Subviews) -> CGFloat {
        guard index > 0 else { return 0 }
        let isSection = subviews[index][SettingsIsSectionLayoutKey.self]
        let previousIsSection = subviews[index - 1][SettingsIsSectionLayoutKey.self]
        return (isSection || previousIsSection) ? SettingsMetrics.sectionGap : 0
    }
}

private struct SettingsGroupBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: SettingsMetrics.groupRadius, style: .continuous)
            .fill(SettingsColors.surface)
    }
}

/// Settings group container.
/// - Containing `SettingsSection`: transparent; each section brings its own title and card.
/// - Containing custom content: draws a rounded card.
struct SettingsCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        SettingsCardStack {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .backgroundPreferenceValue(SettingsCardContainsSectionsKey.self) { containsSections in
            if !containsSections {
                SettingsGroupBackground()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.groupRadius, style: .continuous))
        .transformPreference(SettingsCardContainsSectionsKey.self) { $0 = false }
    }
}

/// Titled settings group: title outside the card (left-aligned with row text), content in a rounded card.
/// An optional `accessory` sits at the right of the title (e.g. a "+" button or a count).
struct SettingsSection<Content: View, Accessory: View>: View {
    let title: String?
    let subtitle: String?
    let content: Content
    let accessory: Accessory

    init(
        _ title: String? = nil,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
        self.accessory = accessory()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title = title {
                SettingsSectionHeader(title: title, subtitle: subtitle) {
                    accessory
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SettingsGroupBackground())
            .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.groupRadius, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .preference(key: SettingsCardContainsSectionsKey.self, value: true)
        .layoutValue(key: SettingsIsSectionLayoutKey.self, value: true)
    }
}

extension SettingsSection where Accessory == EmptyView {
    init(_ title: String? = nil, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, subtitle: subtitle, content: content) { EmptyView() }
    }
}

/// Group title (outside the card). Can also be used alone above a custom card, with a description and trailing actions.
struct SettingsSectionHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let trailing: Trailing

    init(title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: SettingsMetrics.sectionTitleFontSize, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: SettingsMetrics.subtitleFontSize))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .settingsAnchor(title, cornerRadius: 6)
    }
}

extension SettingsSectionHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// Divider between rows inside a card (inset on both sides).
struct SettingsDivider: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(SettingsColors.divider)
            .frame(height: 1 / max(displayScale, 1))
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
    }
}

// MARK: - Rows

/// Standard settings row: title + gray description on the left, control on the right.
/// The `icon` / `iconColor` parameters are kept for compatibility; rows no longer show icons.
struct SettingsRow<Trailing: View>: View {
    let icon: String?
    let iconColor: Color
    let title: String
    let subtitle: String?
    let trailing: Trailing
    let showDivider: Bool

    init(
        icon: String? = nil,
        iconColor: Color = SettingsColors.accent,
        title: String,
        subtitle: String? = nil,
        showDivider: Bool = true,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.showDivider = showDivider
        self.trailing = trailing()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: SettingsMetrics.titleFontSize))
                        .foregroundStyle(SettingsColors.textPrimary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)

                    if let subtitle = subtitle {
                        Text(subtitle)
                            .font(.system(size: SettingsMetrics.subtitleFontSize))
                            .foregroundStyle(SettingsColors.textSecondary)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                }
                .layoutPriority(1)

                Spacer(minLength: 12)

                trailing
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
            .frame(minHeight: SettingsMetrics.rowMinHeight)
            .settingsAnchor(title, cornerRadius: SettingsMetrics.groupRadius - 4)

            if showDivider {
                SettingsDivider()
            }
        }
    }
}

extension SettingsRow where Trailing == EmptyView {
    init(
        icon: String? = nil,
        iconColor: Color = SettingsColors.accent,
        title: String,
        subtitle: String? = nil,
        showDivider: Bool = true
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.showDivider = showDivider
        self.trailing = EmptyView()
    }
}

struct SettingsToggleRow: View {
    let icon: String?
    let iconColor: Color
    let title: String
    let subtitle: String?
    @Binding var isOn: Bool
    let showDivider: Bool

    init(
        icon: String? = nil,
        iconColor: Color = SettingsColors.accent,
        title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        showDivider: Bool = true
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.showDivider = showDivider
    }

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, showDivider: showDivider) {
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
    }
}

/// A picker row for settings (Raycast style: text + arrow, light gray background on hover)
struct SettingsPickerRow<T: Hashable>: View {
    let icon: String?
    let iconColor: Color
    let title: String
    let subtitle: String?
    @Binding var selection: T
    let options: [(T, String)]
    let showDivider: Bool

    init(
        icon: String? = nil,
        iconColor: Color = SettingsColors.accent,
        title: String,
        subtitle: String? = nil,
        selection: Binding<T>,
        options: [(T, String)],
        showDivider: Bool = true
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self._selection = selection
        self.options = options
        self.showDivider = showDivider
    }

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, showDivider: showDivider) {
            SettingsMenuPicker(selection: $selection, options: options)
        }
    }
}

/// Subdued button style: no fill, light gray on hover, slightly darker when pressed. For menu pickers and trailing icon buttons.
struct SettingsQuietButtonStyle: ButtonStyle {
    /// e.g. keeps the pressed-state fill while a dropdown menu is open
    var isActive = false

    func makeBody(configuration: Configuration) -> some View {
        SettingsQuietButtonBody(configuration: configuration, isActive: isActive)
    }

    private struct SettingsQuietButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let isActive: Bool
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(configuration.isPressed || isActive ? SettingsColors.sidebarSelected : (isHovered ? SettingsColors.sidebarHover : .clear))
                }
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovering in
                    withAnimation(SettingsMotion.hover) {
                        isHovered = hovering
                    }
                }
                .animation(SettingsMotion.hover, value: configuration.isPressed)
        }
    }
}

/// Small square icon button at a row end / beside a group title (Raycast style gray background).
struct SettingsIconButton: View {
    let systemName: String
    let help: String
    var size: CGFloat = 24
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(SettingsColors.textPrimary)
                .frame(width: size, height: size)
                .background {
                    RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                        .fill(isHovered ? SettingsColors.sidebarSelected : SettingsColors.surfaceVariant)
                }
                .contentShape(RoundedRectangle(cornerRadius: size * 0.29, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { hovering in
            withAnimation(SettingsMotion.hover) {
                isHovered = hovering
            }
        }
    }
}

struct SettingsButtonRow: View {
    let icon: String?
    let iconColor: Color
    let title: String
    let subtitle: String?
    let buttonTitle: String
    let buttonStyle: ButtonStyleType
    let showDivider: Bool
    let action: () -> Void

    enum ButtonStyleType {
        case normal
        case destructive
    }

    init(
        icon: String? = nil,
        iconColor: Color = SettingsColors.accent,
        title: String,
        subtitle: String? = nil,
        buttonTitle: String,
        buttonStyle: ButtonStyleType = .normal,
        showDivider: Bool = true,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.buttonTitle = buttonTitle
        self.buttonStyle = buttonStyle
        self.showDivider = showDivider
        self.action = action
    }

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, showDivider: showDivider) {
            Button(role: buttonStyle == .destructive ? .destructive : nil, action: action) {
                Text(buttonTitle)
                    .foregroundStyle(buttonStyle == .destructive ? Color.red : SettingsColors.textPrimary)
            }
            .buttonStyle(.bordered)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(2)
        }
    }
}

struct SettingsHintRow: View {
    let text: String
    let showDivider: Bool

    init(_ text: String, showDivider: Bool = true) {
        self.text = text
        self.showDivider = showDivider
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(text)
                .font(.system(size: SettingsMetrics.subtitleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                .padding(.vertical, 10)

            if showDivider {
                SettingsDivider()
            }
        }
    }
}

/// A content container with consistent padding for card content
struct SettingsCardContent<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, 12)
    }
}

/// Input field appearance inside cards: light gray rounded background.
private struct SettingsFieldChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(SettingsColors.surfaceVariant)
            }
    }
}

/// A TextField without focus ring using NSTextField
struct SettingsTextField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        SettingsPlainTextField(placeholder: placeholder, text: $text)
            .modifier(SettingsFieldChrome())
    }
}

private struct SettingsPlainTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String

    func makeNSView(context: Context) -> NSTextField {
        let textField = NSTextField()
        textField.placeholderString = placeholder
        textField.stringValue = text
        textField.delegate = context.coordinator
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = .systemFont(ofSize: 13)
        textField.textColor = .labelColor
        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SettingsPlainTextField

        init(_ parent: SettingsPlainTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            if let textField = obj.object as? NSTextField {
                parent.text = textField.stringValue
            }
        }
    }
}

/// A number TextField without focus ring
struct SettingsNumberField: View {
    @Binding var value: Int

    var body: some View {
        SettingsPlainNumberField(value: $value)
            .modifier(SettingsFieldChrome())
    }
}

private struct SettingsPlainNumberField: NSViewRepresentable {
    @Binding var value: Int

    func makeNSView(context: Context) -> NSTextField {
        let textField = NSTextField()
        textField.stringValue = "\(value)"
        textField.delegate = context.coordinator
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        textField.textColor = .labelColor
        textField.alignment = .center
        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != "\(value)" {
            nsView.stringValue = "\(value)"
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SettingsPlainNumberField

        init(_ parent: SettingsPlainNumberField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            if let textField = obj.object as? NSTextField,
               let intValue = Int(textField.stringValue) {
                parent.value = intValue
            }
        }
    }
}

struct SettingsInfoContent: View {
    let icon: String
    let iconColor: Color
    let title: String
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SettingsColors.textSecondary)
                Text(title)
                    .font(.system(size: SettingsMetrics.titleFontSize, weight: .medium))
                    .foregroundStyle(SettingsColors.textPrimary)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .foregroundStyle(SettingsColors.textTertiary)
                        Text(item)
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SettingsMetrics.rowHorizontalPadding)
    }
}

// MARK: - App Icon View

struct AppIconView: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let appIconImage = loadAppIcon() {
                Image(nsImage: appIconImage)
                    .resizable()
                    .renderingMode(.original)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            } else {
                // Fallback to system icon
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.22)
                        .fill(LinearGradient(
                            colors: [Color(hex: "1976D2"), Color(hex: "42A5F5")],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: size, height: size)

                    Image(systemName: "clipboard.fill")
                        .font(.system(size: size * 0.45, weight: .medium))
                        .foregroundStyle(.white)
                }
            }
        }
    }

    private func loadAppIcon() -> NSImage? {
        // Try to load from AppIconPNG directory first
        if let resourcePath = Bundle.main.resourcePath {
            let iconPath = (resourcePath as NSString).appendingPathComponent("AppIconPNG/AppIcon.png")
            if FileManager.default.fileExists(atPath: iconPath),
               let image = NSImage(contentsOfFile: iconPath) {
                image.isTemplate = false
                return image
            }
        }

        // Fallback to app icon from bundle
        if let iconName = Bundle.main.infoDictionary?["CFBundleIconFile"] as? String,
           let iconPath = Bundle.main.path(forResource: iconName, ofType: "icns"),
           let image = NSImage(contentsOfFile: iconPath) {
            image.isTemplate = false
            return image
        }

        // Try NSApp icon
        guard let appIcon = NSApp.applicationIconImage else { return nil }
        appIcon.isTemplate = false
        return appIcon
    }
}
