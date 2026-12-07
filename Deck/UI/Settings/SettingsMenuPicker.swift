// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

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
