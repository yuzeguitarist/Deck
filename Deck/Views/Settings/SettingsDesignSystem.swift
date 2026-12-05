// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Building blocks of the settings window: colors, sizes, motion, pages, sections and rows.
// Every page is made of these; a page never draws its own cards, rows or headers.

import AppKit
import SwiftUI

// MARK: - Colors

/// Semantic colors of the settings window, built on dynamic system colors and neutral overlays
/// so they hold up on glass, in light and dark mode and with increased contrast.
struct SettingsColors {
    static var background: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    /// Fill of a section card
    static var surface: Color {
        Color(lightOpacity: 0.035, darkOpacity: 0.05)
    }

    /// Fill of fields, keycaps and filled controls inside a card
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

    /// Neutral accent: the settings window never uses the system blue (switches keep the system accent).
    static var accent: Color {
        Color(nsColor: .labelColor)
    }

    /// Fill of a primary button
    static var accentButton: Color {
        Color(light: "1C1C1E", dark: "F2F2F7")
    }

    static var sidebarSelected: Color {
        Color(lightOpacity: 0.085, darkOpacity: 0.11)
    }

    static var sidebarHover: Color {
        Color(lightOpacity: 0.045, darkOpacity: 0.06)
    }

    static var controlHover: Color {
        Color(lightOpacity: 0.06, darkOpacity: 0.08)
    }

    static var controlPressed: Color {
        Color(lightOpacity: 0.1, darkOpacity: 0.13)
    }

    static var menuHighlight: Color {
        Color(lightOpacity: 0.08, darkOpacity: 0.12)
    }

    /// Laid over the glass of a menu
    static var menuVeil: Color {
        Color(nsColor: .windowBackgroundColor).opacity(0.5)
    }

    static var menuHairline: Color {
        Color(lightOpacity: 0.12, darkOpacity: 0.16)
    }

    /// Brief highlight of the row a search jumped to
    static var searchFlash: Color {
        Color(lightOpacity: 0.09, darkOpacity: 0.12)
    }

    static var warning: Color {
        Color(nsColor: .systemOrange)
    }

    static var warningFill: Color {
        Color(nsColor: .systemOrange).opacity(0.08)
    }

    static var warningStroke: Color {
        Color(nsColor: .systemOrange).opacity(0.35)
    }

    static var success: Color {
        Color(nsColor: .systemGreen)
    }

    static var danger: Color {
        Color(nsColor: .systemRed)
    }
}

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

    /// Neutral overlay: black in light mode, white in dark mode.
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

// MARK: - Sizes

nonisolated enum SettingsMetrics {
    static let sidebarWidth: CGFloat = 180
    static let sidebarRowHeight: CGFloat = 26
    static let sidebarRowSpacing: CGFloat = 2
    static let sidebarRowRadius: CGFloat = 8
    static let sidebarIconSize: CGFloat = 20
    static let sidebarGroupGap: CGFloat = 14

    static let contentMaxWidth: CGFloat = 720
    static let contentHorizontalPadding: CGFloat = 20
    static let sectionSpacing: CGFloat = 24
    static let sectionTitleSpacing: CGFloat = 8
    static let footerSpacing: CGFloat = 7

    static let groupRadius: CGFloat = 12
    static let rowHorizontalPadding: CGFloat = 16
    static let rowVerticalPadding: CGFloat = 10
    static let rowMinHeight: CGFloat = 44
    static let rowSpacing: CGFloat = 12

    static let titleFontSize: CGFloat = 13
    static let subtitleFontSize: CGFloat = 11.5
    static let sectionTitleFontSize: CGFloat = 13
    static let footerFontSize: CGFloat = 11.5

    static let controlHeight: CGFloat = 26
    static let controlRadius: CGFloat = 7
    static let fieldWidth: CGFloat = 220
    static let itemIconSize: CGFloat = 24
    static let headerIconSize: CGFloat = 60
}

/// Motion: short effects with no bounce; repositioning eases in and out.
enum SettingsMotion {
    static let hover = Animation.timingCurve(0.4, 1, 0.6, 1, duration: 0.10)
    static let select = Animation.timingCurve(0, 0.4, 0, 1, duration: 0.16)
    static let reposition = Animation.timingCurve(0.4, 0, 0, 1, duration: 0.34)
    static let flashIn = Animation.timingCurve(0, 0.4, 0, 1, duration: 0.16)
    static let flashOut = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.45)
}

// MARK: - Search anchors

/// Rows and section titles use their own title as a search anchor,
/// so an entry of the search index with the same title can scroll to them.
enum SettingsSearchAnchor {
    static func id(_ key: String) -> String {
        "settings-anchor:" + key
    }
}

private struct SettingsFlashAnchorKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// Anchor currently flashing
    var settingsFlashAnchor: String? {
        get { self[SettingsFlashAnchorKey.self] }
        set { self[SettingsFlashAnchorKey.self] = newValue }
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
    /// Lets settings search find this view and briefly highlights it after a jump.
    func settingsAnchor(_ key: String, cornerRadius: CGFloat = 8) -> some View {
        modifier(SettingsAnchorModifier(key: key, cornerRadius: cornerRadius))
    }
}

// MARK: - Page

/// A settings page: an optional header over its sections, with uniform margins and width.
/// Scrolls to and highlights the row a settings search jumped to.
struct SettingsPage<Header: View, Content: View>: View {
    @ObservedObject private var navigation = SettingsNavigationState.shared
    @Environment(\.settingsCurrentPageTab) private var pageTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flashAnchor: String?
    @State private var flashTask: Task<Void, Never>?
    private let header: Header
    private let content: Content

    init(@ViewBuilder header: () -> Header, @ViewBuilder content: () -> Content) {
        self.header = header()
        self.content = content()
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
                    header
                    content
                }
                .environment(\.settingsFlashAnchor, flashAnchor)
                .frame(maxWidth: SettingsMetrics.contentMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, SettingsMetrics.contentHorizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 32)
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
            // A page that just appeared waits one frame for layout before scrolling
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

extension SettingsPage where Header == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(header: { EmptyView() }, content: content)
    }
}

/// Header of a feature page: its icon, name and what it does, centered over the sections.
struct SettingsPageHeader<Icon: View>: View {
    let title: String
    let subtitle: String?
    let icon: Icon

    init(title: String, subtitle: String? = nil, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon()
    }

    var body: some View {
        VStack(spacing: 0) {
            icon
                .frame(width: SettingsMetrics.headerIconSize, height: SettingsMetrics.headerIconSize)
                .shadow(color: .black.opacity(0.10), radius: 6, y: 3)
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(SettingsColors.textPrimary)
                .padding(.top, 14)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 5)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 18)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension SettingsPageHeader where Icon == SettingsTabIcon {
    /// The header of a sidebar page, with its sidebar icon.
    init(tab: SettingsTab, subtitle: String? = nil) {
        self.init(title: tab.displayName, subtitle: subtitle) {
            SettingsTabIcon(tab: tab, size: SettingsMetrics.headerIconSize)
        }
    }
}

// MARK: - Sections

/// A titled group: the title above a rounded card, an optional note below it,
/// and an optional accessory (an add button, a count) at the right of the title.
struct SettingsSection<Content: View, Accessory: View>: View {
    let title: String?
    let footer: String?
    let content: Content
    let accessory: Accessory

    init(
        _ title: String? = nil,
        footer: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.footer = footer
        self.content = content()
        self.accessory = accessory()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                SettingsSectionTitle(title: title) {
                    accessory
                }
                .padding(.bottom, SettingsMetrics.sectionTitleSpacing)
            }

            SettingsCard {
                content
            }

            if let footer, !footer.isEmpty {
                SettingsFooterText(footer)
                    .padding(.top, SettingsMetrics.footerSpacing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension SettingsSection where Accessory == EmptyView {
    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, footer: footer, content: content) { EmptyView() }
    }
}

/// The title of a section, outside its card.
struct SettingsSectionTitle<Trailing: View>: View {
    let title: String
    let trailing: Trailing

    init(title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(.system(size: SettingsMetrics.sectionTitleFontSize, weight: .medium))
                .foregroundStyle(SettingsColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing
        }
        .frame(minHeight: 20)
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .settingsAnchor(title, cornerRadius: 6)
    }
}

/// A note under a section card.
struct SettingsFooterText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: SettingsMetrics.footerFontSize))
            .foregroundStyle(SettingsColors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
    }
}

/// A rounded card. Sections draw one around their rows; use it directly only for content that is not rows.
struct SettingsCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: SettingsMetrics.groupRadius, style: .continuous)
                .fill(SettingsColors.surface)
        }
        .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.groupRadius, style: .continuous))
    }
}

/// Line between two rows of a card, inset on both sides.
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

/// The text half of a row: a title with an optional grey line under it.
struct SettingsRowText: View {
    let title: String
    var subtitle: String?
    var titleFont: Font = .system(size: SettingsMetrics.titleFontSize)
    var titleColor: Color = SettingsColors.textPrimary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(titleFont)
                .foregroundStyle(titleColor)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: SettingsMetrics.subtitleFontSize))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
        }
        // However wide the control beside it, a title keeps room for a few words.
        .frame(minWidth: 80, alignment: .leading)
    }
}

/// A row: title and grey line on the left, a control on the right.
struct SettingsRow<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let showDivider: Bool
    let trailing: Trailing

    init(
        title: String,
        subtitle: String? = nil,
        showDivider: Bool = true,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.showDivider = showDivider
        self.trailing = trailing()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                SettingsRowText(title: title, subtitle: subtitle)
                    .layoutPriority(1)
                Spacer(minLength: SettingsMetrics.rowSpacing)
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
    init(title: String, subtitle: String? = nil, showDivider: Bool = true) {
        self.init(title: title, subtitle: subtitle, showDivider: showDivider) { EmptyView() }
    }
}

struct SettingsToggleRow: View {
    let title: String
    let subtitle: String?
    @Binding var isOn: Bool
    let showDivider: Bool

    init(title: String, subtitle: String? = nil, isOn: Binding<Bool>, showDivider: Bool = true) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.showDivider = showDivider
    }

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, showDivider: showDivider) {
            SettingsSwitch(isOn: $isOn)
                .accessibilityLabel(title)
        }
    }
}

struct SettingsPickerRow<Value: Hashable>: View {
    let title: String
    let subtitle: String?
    @Binding var selection: Value
    let options: [SettingsMenuOption<Value>]
    var unlistedSelectionTitle: String?
    let showDivider: Bool

    init(
        title: String,
        subtitle: String? = nil,
        selection: Binding<Value>,
        options: [(Value, String)],
        unlistedSelectionTitle: String? = nil,
        showDivider: Bool = true
    ) {
        self.title = title
        self.subtitle = subtitle
        self._selection = selection
        self.options = options.map { SettingsMenuOption($0.0, $0.1) }
        self.unlistedSelectionTitle = unlistedSelectionTitle
        self.showDivider = showDivider
    }

    init(
        title: String,
        subtitle: String? = nil,
        selection: Binding<Value>,
        items: [SettingsMenuOption<Value>],
        unlistedSelectionTitle: String? = nil,
        showDivider: Bool = true
    ) {
        self.title = title
        self.subtitle = subtitle
        self._selection = selection
        self.options = items
        self.unlistedSelectionTitle = unlistedSelectionTitle
        self.showDivider = showDivider
    }

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, showDivider: showDivider) {
            SettingsMenuPicker(selection: $selection, items: options, unlistedSelectionTitle: unlistedSelectionTitle)
                .accessibilityLabel(title)
        }
    }
}

struct SettingsButtonRow: View {
    let title: String
    let subtitle: String?
    let buttonTitle: String
    let role: SettingsButtonStyle.Role
    let showDivider: Bool
    let action: () -> Void

    init(
        title: String,
        subtitle: String? = nil,
        buttonTitle: String,
        role: SettingsButtonStyle.Role = .secondary,
        showDivider: Bool = true,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.buttonTitle = buttonTitle
        self.role = role
        self.showDivider = showDivider
        self.action = action
    }

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, showDivider: showDivider) {
            Button(buttonTitle, action: action)
                .buttonStyle(SettingsButtonStyle(role: role))
                .fixedSize()
        }
    }
}

/// A row whose control is too wide to sit beside its title: the title, then the control under it.
struct SettingsStackedRow<Content: View>: View {
    let title: String
    let subtitle: String?
    let showDivider: Bool
    let content: Content

    init(title: String, subtitle: String? = nil, showDivider: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.showDivider = showDivider
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsRowText(title: title, subtitle: subtitle)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, 12)
            .settingsAnchor(title, cornerRadius: SettingsMetrics.groupRadius - 4)

            if showDivider {
                SettingsDivider()
            }
        }
    }
}

/// A read-only value on the right of a row.
struct SettingsValueRow: View {
    let title: String
    var subtitle: String?
    let value: String
    var monospaced = false
    var showDivider = true

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, showDivider: showDivider) {
            Text(value)
                .font(monospaced ? .system(size: SettingsMetrics.titleFontSize, design: .monospaced) : .system(size: SettingsMetrics.titleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }
}

/// A row that opens something: a page further in (chevron) or a link (arrow out).
struct SettingsLinkRow: View {
    let title: String
    var subtitle: String?
    var value: String?
    var icon: SettingsItemIcon?
    var opensExternally = false
    var showDivider = true
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    if let icon {
                        icon
                    }
                    SettingsRowText(title: title, subtitle: subtitle)
                    Spacer(minLength: SettingsMetrics.rowSpacing)
                    if let value {
                        Text(value)
                            .font(.system(size: SettingsMetrics.titleFontSize))
                            .foregroundStyle(SettingsColors.textSecondary)
                            .lineLimit(1)
                    }
                    Image(systemName: opensExternally ? "arrow.up.right" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SettingsColors.textTertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                .frame(minHeight: SettingsMetrics.rowMinHeight)
                .background {
                    RoundedRectangle(cornerRadius: SettingsMetrics.groupRadius - 4, style: .continuous)
                        .fill(isHovered ? SettingsColors.sidebarHover : .clear)
                        .padding(4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .settingsAnchor(title, cornerRadius: SettingsMetrics.groupRadius - 4)

            if showDivider {
                SettingsDivider()
            }
        }
    }
}

/// A row of a list (an account, an app, a plugin, a device): icon, title and grey line, controls on the right.
struct SettingsItemRow<Trailing: View>: View {
    let icon: SettingsItemIcon?
    let title: String
    var subtitle: String?
    var isDimmed = false
    var showDivider = true
    let trailing: Trailing

    init(
        icon: SettingsItemIcon?,
        title: String,
        subtitle: String? = nil,
        isDimmed: Bool = false,
        showDivider: Bool = true,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.isDimmed = isDimmed
        self.showDivider = showDivider
        self.trailing = trailing()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                if let icon {
                    icon
                        .opacity(isDimmed ? 0.5 : 1)
                }
                SettingsRowText(
                    title: title,
                    subtitle: subtitle,
                    titleColor: isDimmed ? SettingsColors.textSecondary : SettingsColors.textPrimary
                )
                .layoutPriority(1)
                Spacer(minLength: SettingsMetrics.rowSpacing)
                trailing
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, 9)
            .frame(minHeight: 50)
            .settingsAnchor(title, cornerRadius: SettingsMetrics.groupRadius - 4)

            if showDivider {
                SettingsDivider()
            }
        }
    }
}

extension SettingsItemRow where Trailing == EmptyView {
    init(icon: SettingsItemIcon?, title: String, subtitle: String? = nil, isDimmed: Bool = false, showDivider: Bool = true) {
        self.init(icon: icon, title: title, subtitle: subtitle, isDimmed: isDimmed, showDivider: showDivider) { EmptyView() }
    }
}

/// Icon at the start of a list row.
struct SettingsItemIcon: View {
    enum Source {
        /// An app's icon, found by bundle identifier or path; falls back to the symbol.
        case app(bundleIdentifier: String?, path: String?, fallbackSymbol: String)
        /// The icon of the first of these apps that is installed, else the fallback tile.
        case firstApp(bundleIdentifiers: [String], fallback: SettingsItemIconFallback)
        /// A symbol on a colored tile.
        case tile(symbol: String, top: String, bottom: String)
        /// A mark from the asset catalog, white on a colored tile.
        case mark(String, background: String)
        /// A grey symbol without a tile.
        case symbol(String)
        case image(NSImage)
    }

    let source: Source
    var size: CGFloat = SettingsMetrics.itemIconSize

    var body: some View {
        Group {
            switch source {
            case .app(let bundleIdentifier, let path, let fallbackSymbol):
                if let image = SettingsAppIcons.icon(bundleIdentifier: bundleIdentifier, path: path) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    SettingsSymbolTile(symbol: fallbackSymbol, top: "8E8E93", bottom: "636366", size: size)
                }
            case .firstApp(let identifiers, let fallback):
                if let image = identifiers.lazy.compactMap({ SettingsAppIcons.icon(bundleIdentifier: $0, path: nil) }).first {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        // App icons carry a transparent margin; scale so their tile matches the others.
                        .scaleEffect(1.2)
                } else {
                    fallback.view(size: size)
                }
            case .tile(let symbol, let top, let bottom):
                SettingsSymbolTile(symbol: symbol, top: top, bottom: bottom, size: size)
            case .mark(let name, let background):
                SettingsItemIconFallback.asset(name, background: background).view(size: size)
            case .symbol(let name):
                Image(systemName: name)
                    .font(.system(size: size * 0.62, weight: .regular))
                    .foregroundStyle(SettingsColors.textSecondary)
            case .image(let image):
                Image(nsImage: image)
                    .resizable()
                    .renderingMode(image.isTemplate ? .template : .original)
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(SettingsColors.textPrimary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// What stands in for an app icon when the app is not installed.
enum SettingsItemIconFallback {
    case tile(symbol: String, top: String, bottom: String)
    case asset(String, background: String)

    @ViewBuilder
    func view(size: CGFloat) -> some View {
        switch self {
        case .tile(let symbol, let top, let bottom):
            SettingsSymbolTile(symbol: symbol, top: top, bottom: bottom, size: size)
        case .asset(let name, let background):
            let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            shape
                .fill(Color(hex: background))
                .overlay {
                    Image(name)
                        .resizable()
                        .renderingMode(.template)
                        .aspectRatio(contentMode: .fit)
                        .foregroundStyle(.white)
                        .padding(size * 0.2)
                }
                .overlay { shape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5) }
        }
    }
}

/// A symbol on a small rounded tile with a vertical gradient.
struct SettingsSymbolTile: View {
    let symbol: String
    let top: String
    let bottom: String
    var size: CGFloat = SettingsMetrics.itemIconSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        shape
            .fill(LinearGradient(colors: [Color(hex: top), Color(hex: bottom)], startPoint: .top, endPoint: .bottom))
            .overlay { shape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5) }
            .overlay {
                SettingsCenteredSymbol(name: symbol, pointSize: size * 0.5, color: .white)
            }
            .frame(width: size, height: size)
    }
}

/// Shortcut reference: what a key combination does, its keys on the right.
struct SettingsKeysRow: View {
    let title: String
    let keys: [String]
    var showDivider = true

    var body: some View {
        SettingsRow(title: title, showDivider: showDivider) {
            HStack(spacing: 4) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                    SettingsKeycap(symbol: key, size: 11.5)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(keys.joined(separator: " "))
        }
    }
}

/// A short grey note inside a card.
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

/// The only row of an empty list.
struct SettingsEmptyRow: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(spacing: 3) {
            Text(title)
                .font(.system(size: SettingsMetrics.titleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: SettingsMetrics.subtitleFontSize))
                    .foregroundStyle(SettingsColors.textTertiary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .padding(.vertical, 18)
    }
}

/// "+ Add …" at the end of a list.
struct SettingsAddRowLabel: View {
    let title: String
    var isOpen = false
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: SettingsMetrics.rowSpacing) {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(SettingsColors.textSecondary)
                .frame(width: SettingsMetrics.itemIconSize, height: SettingsMetrics.itemIconSize)
            Text(title)
                .font(.system(size: SettingsMetrics.titleFontSize))
                .foregroundStyle(SettingsColors.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .frame(height: 44)
        .background {
            RoundedRectangle(cornerRadius: SettingsMetrics.groupRadius - 4, style: .continuous)
                .fill(isOpen ? SettingsColors.sidebarSelected : (isHovered ? SettingsColors.sidebarHover : .clear))
                .padding(4)
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

/// A notice inside a card, or on its own between sections.
struct SettingsBanner<Actions: View>: View {
    enum Kind {
        case warning
        case info
    }

    let kind: Kind
    var title: String?
    let message: String
    let actions: Actions

    init(_ kind: Kind, title: String? = nil, message: String, @ViewBuilder actions: () -> Actions) {
        self.kind = kind
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: kind == .warning ? "exclamationmark.triangle" : "info.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(kind == .warning ? SettingsColors.warning : SettingsColors.textSecondary)
                .frame(width: 16)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                if let title {
                    Text(title)
                        .font(.system(size: SettingsMetrics.titleFontSize, weight: .medium))
                        .foregroundStyle(SettingsColors.textPrimary)
                }
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                actions
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(kind == .warning ? SettingsColors.warningFill : SettingsColors.surfaceVariant)
        }
        .overlay {
            if kind == .warning {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(SettingsColors.warningStroke, lineWidth: 1)
            }
        }
    }
}

extension SettingsBanner where Actions == EmptyView {
    init(_ kind: Kind, title: String? = nil, message: String) {
        self.init(kind, title: title, message: message) { EmptyView() }
    }
}

/// A dot and a word for the state of a service.
struct SettingsStatusLabel: View {
    enum State {
        case on
        case off
        case working
        case warning
    }

    let state: State
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            if state == .working {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
            }
            Text(text)
                .font(.system(size: SettingsMetrics.titleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
                .lineLimit(1)
        }
    }

    private var color: Color {
        switch state {
        case .on: return SettingsColors.success
        case .off: return Color(nsColor: .tertiaryLabelColor)
        case .working: return SettingsColors.textTertiary
        case .warning: return SettingsColors.warning
        }
    }
}

// MARK: - Icons

/// App icons for list rows, cached by bundle identifier or path.
@MainActor
enum SettingsAppIcons {
    private static var cache: [String: NSImage?] = [:]

    static func icon(bundleIdentifier: String?, path: String?) -> NSImage? {
        let key = (bundleIdentifier ?? "") + "|" + (path ?? "")
        if let cached = cache[key] { return cached }
        var image: NSImage?
        if let path, FileManager.default.fileExists(atPath: path) {
            image = IconCache.shared.icon(forFile: path)
        } else if let bundleIdentifier,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            image = IconCache.shared.icon(forFile: url.path)
        }
        cache[key] = image
        return image
    }
}

/// Sidebar and header icon: a rounded tile with a symbol, or the app icon for About.
struct SettingsTabIcon: View {
    let tab: SettingsTab
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        switch tab.tile {
        case .appIcon:
            AppIconView(size: size + 2)
                .frame(width: size, height: size)
        case .neutral:
            shape
                .fill(LinearGradient(
                    colors: [Color(light: "FFFFFF", dark: "6A6A70"), Color(light: "E6E6E9", dark: "48484D")],
                    startPoint: .top,
                    endPoint: .bottom
                ))
                .overlay {
                    shape.strokeBorder(Color(lightOpacity: 0.10, darkOpacity: 0.10), lineWidth: 0.5)
                }
                .overlay {
                    SettingsCenteredSymbol(name: tab.icon, pointSize: size * 0.52, color: Color(light: "48484D", dark: "F2F2F7"))
                }
                .frame(width: size, height: size)
        case .gradient(let top, let bottom):
            gradientTile(top: top, bottom: bottom, shape: shape)
        case .orbitIcon:
            if let image = Self.orbitImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                    }
            } else {
                gradientTile(top: "5ED8EE", bottom: "14A3C7", shape: shape)
            }
        }
    }

    private static let orbitImage = OrbitResources.iconImage()

    private func gradientTile(top: String, bottom: String, shape: RoundedRectangle) -> some View {
        shape
            .fill(LinearGradient(colors: [Color(hex: top), Color(hex: bottom)], startPoint: .top, endPoint: .bottom))
            .overlay {
                shape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
            }
            .overlay {
                SettingsCenteredSymbol(name: tab.icon, pointSize: size * 0.52, color: .white)
            }
            .frame(width: size, height: size)
    }
}

/// An SF Symbol optically centered in its frame. A symbol's own frame follows type metrics, and
/// a lopsided symbol looks off center even when its bounds are centered, so the symbol is moved
/// to put the midpoint of its ink's bounds and its ink's center of mass on the frame's center.
struct SettingsCenteredSymbol: View {
    let name: String
    let pointSize: CGFloat
    var weight: NSFont.Weight = .semibold
    let color: Color

    var body: some View {
        if let glyph = SettingsSymbolGlyphs.glyph(name, pointSize: pointSize, weight: weight) {
            Image(nsImage: glyph.image)
                .renderingMode(.template)
                .foregroundStyle(color)
                .offset(glyph.offset)
                .accessibilityHidden(true)
        }
    }
}

/// Symbol images and the offsets that center their ink, cached by symbol, size and weight.
@MainActor
enum SettingsSymbolGlyphs {
    struct Glyph {
        let image: NSImage
        let offset: CGSize
    }

    private static var cache: [String: Glyph] = [:]

    static func glyph(_ name: String, pointSize: CGFloat, weight: NSFont.Weight) -> Glyph? {
        let key = "\(name)|\(pointSize)|\(weight.rawValue)"
        if let cached = cache[key] { return cached }
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)) else { return nil }
        // A symbol image is laid out by its cap-height alignment rect; a plain image by its bounds.
        let image = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            return true
        }
        image.isTemplate = true
        let glyph = Glyph(image: image, offset: inkOffset(of: symbol))
        cache[key] = glyph
        return glyph
    }

    /// How far to move the image so its optical center lands on its own center.
    private static func inkOffset(of image: NSImage) -> CGSize {
        let scale: CGFloat = 4
        let size = image.size
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let bitmap = NSBitmapImageRep(
                  bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32
              ),
              let context = NSGraphicsContext(bitmapImageRep: bitmap),
              let pixels = bitmap.bitmapData else { return .zero }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        NSGraphicsContext.restoreGraphicsState()

        // Rows run top to bottom in the bitmap's memory.
        var minX = width, maxX = -1, minY = height, maxY = -1
        var mass: CGFloat = 0, massX: CGFloat = 0, massY: CGFloat = 0
        for y in 0..<height {
            for x in 0..<width {
                let alpha = pixels[(y * width + x) * 4 + 3]
                guard alpha > 0 else { continue }
                let weight = CGFloat(alpha) / 255
                mass += weight
                massX += weight * (CGFloat(x) + 0.5)
                massY += weight * (CGFloat(y) + 0.5)
                guard alpha > 32 else { continue }
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY, mass > 0 else { return .zero }
        let centerX = (CGFloat(minX + maxX + 1) / 2 + massX / mass) / 2 / scale
        let centerY = (CGFloat(minY + maxY + 1) / 2 + massY / mass) / 2 / scale
        return CGSize(width: size.width / 2 - centerX, height: size.height / 2 - centerY)
    }
}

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
        if let resourcePath = Bundle.main.resourcePath {
            let iconPath = (resourcePath as NSString).appendingPathComponent("AppIconPNG/AppIcon.png")
            if FileManager.default.fileExists(atPath: iconPath),
               let image = NSImage(contentsOfFile: iconPath) {
                image.isTemplate = false
                return image
            }
        }

        if let iconName = Bundle.main.infoDictionary?["CFBundleIconFile"] as? String,
           let iconPath = Bundle.main.path(forResource: iconName, ofType: "icns"),
           let image = NSImage(contentsOfFile: iconPath) {
            image.isTemplate = false
            return image
        }

        guard let appIcon = NSApp.applicationIconImage else { return nil }
        appIcon.isTemplate = false
        return appIcon
    }
}
