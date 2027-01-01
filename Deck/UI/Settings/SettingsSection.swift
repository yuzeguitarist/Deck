// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A titled group: the title above a rounded card, an optional note below it,
/// and an optional accessory (an add button, a count) at the right of the title.
struct SettingsSection<Content: View, Accessory: View>: View {
    let title: String?
    let footer: AttributedString?
    let content: Content
    let accessory: Accessory

    init(
        _ title: String? = nil,
        footer: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.init(title, attributedFooter: footer.map { AttributedString($0) }, content: content, accessory: accessory)
    }

    init(
        _ title: String?,
        attributedFooter: AttributedString?,
        @ViewBuilder content: () -> Content,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.footer = attributedFooter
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

            if let footer, !footer.characters.isEmpty {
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
    let text: AttributedString

    init(_ text: String) {
        self.text = AttributedString(text)
    }

    init(_ text: AttributedString) {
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
