// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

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
