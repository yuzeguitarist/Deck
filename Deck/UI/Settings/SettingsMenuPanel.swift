// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct SettingsMenuPanel: View {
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

struct SettingsMenuIconView: View {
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
struct SettingsMenuSurface: ViewModifier {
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
