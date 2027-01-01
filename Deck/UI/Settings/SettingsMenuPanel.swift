// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct SettingsMenuPanel: View {
    @ObservedObject var model: SettingsMenuModel
    let size: CGSize
    let scrolls: Bool
    let onHover: (Bool) -> Void

    /// Where the rows are, from the upper edge of what is in sight.
    @State private var rows = CGRect.zero
    @State private var listHeight: CGFloat = 0
    private nonisolated static let scrollSpace = "menu list"

    var body: some View {
        list
            .frame(width: size.width, height: size.height, alignment: .top)
            .modifier(SettingsMenuSurface())
            .onHover(perform: onHover)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
    }

    /// What is searched for, on a line of its own. The list ends at the line below it.
    private var search: some View {
        HStack(spacing: SettingsMenuMetrics.iconSpacing) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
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
        .padding(.horizontal, SettingsMenuMetrics.textInset)
        .frame(height: SettingsMenuMetrics.searchHeight)
        .overlay(alignment: .bottom) {
            SettingsColors.divider
                .frame(height: 1)
                .padding(.horizontal, SettingsMenuMetrics.textInset)
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            if model.searchable { search }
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
                    .padding(SettingsMenuMetrics.padding)
                    .padding(.trailing, scrolls ? SettingsMenuMetrics.scrollGutter : 0)
                    .background(SettingsMenuRows(model: model))
                    // A list that scrolls leaves a finger the time to set out with it.
                    .background(TouchHoldArea(rest: scrolls ? 0.15 : 0, accepts: { model.entry(at: $0) != nil }) { model.follow($0, at: $1.placeOnScreen) })
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.scrollSpace)) } action: { rows = $0 }
                }
                .coordinateSpace(name: Self.scrollSpace)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                // The rows that are left run out of sight instead of ending at an edge.
                .overlay(alignment: .bottom) {
                    ProgressiveBlur(edge: .bottom)
                        .frame(height: model.rowHeight)
                        .opacity(isCutOff ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: isCutOff)
                }
                .overlay(alignment: .topTrailing) { if scrolls { knob } }
                // A search can find more than the menu has room for.
                .scrollDisabled(!scrolls && model.query.isEmpty)
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.never)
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
    }

    /// Whether there is more below.
    private var isCutOff: Bool { scrolls && rows.maxY - listHeight > 1 }

    /// The scroll bar of the menu. It always shows, since nothing else tells that a menu goes on.
    private var knob: some View {
        let inset = SettingsMenuMetrics.cornerRadius / 2
        let track = max(0, listHeight - inset * 2)
        let share = rows.height > 0 ? min(1, listHeight / rows.height) : 1
        return Capsule()
            .fill(Const.adaptiveGray(0.28, darkOpacity: 0.34))
            .frame(width: 4, height: max(24, track * share))
            .offset(y: inset + (rows.height > 0 ? -rows.minY / rows.height * track : 0))
            .padding(.trailing, 4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
        case .note:
            Text(entry.title)
                .font(.system(size: SettingsMenuMetrics.noteFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, SettingsMenuMetrics.rowHorizontalPadding)
                .frame(height: SettingsMenuMetrics.height(of: entry, in: size.width))
        case .header:
            Text(entry.title)
                .font(.system(size: SettingsMenuMetrics.headerFontSize, weight: .semibold))
                .foregroundStyle(SettingsColors.textTertiary)
                .lineLimit(1)
                .padding(.horizontal, SettingsMenuMetrics.rowHorizontalPadding)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity, alignment: .bottomLeading)
                .frame(height: SettingsMenuMetrics.headerHeight, alignment: .bottomLeading)
        case .custom:
            entry.content?(model.dismiss).view
                .frame(maxWidth: .infinity)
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
            if entry.submenu != nil {
                HStack(spacing: SettingsMenuMetrics.valueSpacing) {
                    if let value = entry.value {
                        Text(value)
                            .font(.system(size: SettingsMenuMetrics.fontSize))
                            .foregroundStyle(SettingsColors.textSecondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(SettingsColors.textTertiary)
                        .frame(width: SettingsMenuMetrics.chevronWidth)
                }
            } else if let value = entry.value {
                Text(value)
                    .font(.system(size: SettingsMenuMetrics.fontSize))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            if entry.submenu == nil, model.showsChecks {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .frame(width: SettingsMenuMetrics.checkWidth)
                    .opacity(entry.isChecked ? 1 : 0)
                    .padding(.leading, SettingsMenuMetrics.checkSpacing - SettingsMenuMetrics.iconSpacing)
            }
        }
        .padding(.horizontal, SettingsMenuMetrics.rowHorizontalPadding)
        .frame(height: entry.subtitle == nil ? model.rowHeight : SettingsMenuMetrics.rowWithSubtitleHeight)
        .background {
            RoundedRectangle(cornerRadius: min(SettingsMenuMetrics.rowRadius, model.rowHeight / 2), style: .continuous)
                .fill(highlighted ? SettingsColors.menuHighlight : .clear)
        }
        .background { if entry.submenu != nil { SettingsMenuRowAnchor(model: model, index: index) } }
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering { model.pointerEntered(index) }
        }
        .onTapGesture {
            model.choose(index)
        }
        .opacity(entry.isEnabled ? 1 : 0.4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([entry.title, entry.subtitle, entry.value].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(entry.isChecked ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.choose(index) }
    }

    private var titleColor: Color {
        if entry.isDestructive { return Color(nsColor: .systemRed) }
        return SettingsColors.textPrimary
    }
}

/// Tells the menu where its entries are.
private struct SettingsMenuRows: NSViewRepresentable {
    let model: SettingsMenuModel

    func makeNSView(context: Context) -> NSView {
        let view = FlippedView()
        model.rows = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Tells the menu where an entry is, to open its submenu beside it.
private struct SettingsMenuRowAnchor: NSViewRepresentable {
    let model: SettingsMenuModel
    let index: Int

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        model.anchors.setObject(view, forKey: index as NSNumber)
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
        case .dot(let color):
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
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
        if #available(macOS 26.0, *), !reduceTransparency {
            content
                .clipShape(shape)
                .modifier(GlassSheet(color: SettingsColors.menuSheet, shape: shape))
                .background(BackdropBlur(radius: 10, cornerRadius: SettingsMenuMetrics.cornerRadius))
        } else {
            content
                .clipShape(shape)
                .background {
                    shape
                        .fill(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.regularMaterial))
                        .overlay(shape.strokeBorder(SettingsColors.menuHairline, lineWidth: 0.5))
                }
                .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
        }
    }
}
