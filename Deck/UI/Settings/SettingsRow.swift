// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Building blocks of the settings window: colors, sizes, motion, pages, sections and rows.
// Every page is made of these; a page never draws its own cards, rows or headers.

import SwiftUI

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

/// What keys do, one keycap for each key or chord.
struct SettingsKeyReference: Identifiable {
    let title: String
    let keys: [String]

    var id: String { title }
}

/// Keys that are only explained, not set, in two columns side by side, so a long list stays short.
struct SettingsKeysGrid: View {
    let columns: [[SettingsKeyReference]]

    var body: some View {
        HStack(alignment: .top, spacing: SettingsMetrics.rowHorizontalPadding * 2) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                VStack(spacing: 0) {
                    ForEach(Array(column.enumerated()), id: \.element.id) { index, reference in
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            Text(reference.title)
                                .font(.system(size: SettingsMetrics.titleFontSize))
                                .foregroundStyle(SettingsColors.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            HStack(spacing: 4) {
                                ForEach(Array(reference.keys.enumerated()), id: \.offset) { _, key in
                                    SettingsKeycap(symbol: key, size: 11.5)
                                }
                            }
                            .fixedSize()
                        }
                        .frame(minHeight: SettingsMetrics.rowMinHeight - 4)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(reference.title + " " + reference.keys.joined(separator: " "))
                        if index < column.count - 1 {
                            SettingsDivider()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .padding(.vertical, 2)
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
