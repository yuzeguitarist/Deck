// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

@MainActor
@Observable
final class AccessibilityGuideModel {
    /// Whether the icon has arrived that flies to the tile.
    var hasIcon = false
    var isDragging = false
    var isLimited = false
    /// When the list took Deck.
    @ObservationIgnored var droppedAt: ContinuousClock.Instant?
    /// It took Deck, and nothing changed.
    var wasInVain = false
    @ObservationIgnored var onClose: () -> Void = {}

    func drop() {
        droppedAt = .now
        wasInVain = false
    }

    func reset() {
        hasIcon = false
        isDragging = false
        isLimited = false
        droppedAt = nil
        wasInVain = false
    }
}

/// Beside System Settings, with a draggable tile only where the list accepts it.
struct AccessibilityGuideView: View {
    static let size = CGSize(width: 440, height: 72)
    static let cornerRadius: CGFloat = 26
    /// The shadow of the glass needs this much room around it.
    static let margin: CGFloat = 44
    private static let iconSize: CGFloat = 32
    private static let padding: CGFloat = 12
    private static let tilePadding: CGFloat = 8

    /// The tile's icon in the window, from its bottom left corner.
    static let iconFrame = CGRect(
        x: margin + padding + tilePadding, y: margin + (size.height - iconSize) / 2, width: iconSize, height: iconSize
    )

    @Bindable var model: AccessibilityGuideModel
    let usesAddButton: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            if usesAddButton {
                icon.padding(.leading, Self.tilePadding).accessibilityHidden(true)
            } else {
                AppDragTile(isDragging: $model.isDragging, onDrop: model.drop) { tile }
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Deck")
                    .accessibilityHint(NSLocalizedString("将 Deck 拖到列表中", comment: "Accessibility guide: title"))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .lineLimit(2)
            }
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity, alignment: .leading)
            SettingsIconButton(systemName: "xmark", help: NSLocalizedString("关闭", comment: "Close"), size: 22, action: model.onClose)
        }
        .padding(Self.padding)
        .frame(width: Self.size.width, height: Self.size.height)
        .modifier(GuideSurface(cornerRadius: Self.cornerRadius))
        .padding(Self.margin)
    }

    private var title: String {
        if usesAddButton { return model.isLimited ? AccessibilityPermission.limitedTitle : AccessibilityPermission.addTitle }
        return model.wasInVain
            ? NSLocalizedString("请再拖一次", comment: "Accessibility guide: title after a drop without effect")
            : NSLocalizedString("将 Deck 拖到列表中", comment: "Accessibility guide: title")
    }

    private var detail: String {
        if usesAddButton { return model.isLimited ? AccessibilityPermission.limitedDetail : AccessibilityPermission.addDetail }
        return model.wasInVain
            ? NSLocalizedString("已移除旧版本的 Deck 留下的权限。", comment: "Accessibility guide: the entry of a Deck with another signature was removed")
            : NSLocalizedString(
                "如果 Deck 已在列表中，请打开其开关。若 macOS 请求“输入监控”，请允许。",
                comment: "Accessibility guide: Deck is in the list already, and Input Monitoring may also be needed for shortcuts"
            )
    }

    private var arrow: some View {
        Image(systemName: "arrow.up")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(SettingsColors.textSecondary)
            .phaseAnimator([false, true]) { image, isUp in
                image.offset(y: reduceMotion ? 0 : isUp ? -3 : 2)
            } animation: { _ in .easeInOut(duration: 0.7) }
            .frame(width: 20)
    }

    private var icon: some View {
        AppIconView(size: Self.iconSize)
            // Not 0: it has to be drawn before the icon arrives.
            .opacity(model.hasIcon ? 1 : 0.01)
    }

    private var tile: some View {
        HStack(spacing: 8) {
            icon
            Text(verbatim: "Deck")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(SettingsColors.textPrimary)
            arrow
        }
        .padding(.horizontal, Self.tilePadding)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Self.cornerRadius - Self.padding, style: .continuous).fill(SettingsColors.surfaceVariant)
        )
        .opacity(model.isDragging ? 0.35 : 1)
    }
}

/// Liquid Glass that can be read over anything, and a material before macOS 26.
private struct GuideSurface: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *), !reduceTransparency {
            content
                .modifier(GlassSheet(color: SettingsColors.menuSheet, shape: shape))
                .background(BackdropBlur(radius: 10, cornerRadius: cornerRadius))
        } else {
            content
                .background(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.regularMaterial), in: shape)
                .overlay(shape.strokeBorder(SettingsColors.menuHairline, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
        }
    }
}
