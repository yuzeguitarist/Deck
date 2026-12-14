// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Single fixed-height (`32 pt`) row in the Paste Stack / Queue Mode HUD.
struct PasteQueueHUDRowView: View, Equatable {
    private static let accessibilityListFormatter = ListFormatter()

    let snapshot: PasteQueueHUDRowSnapshot
    let position: Int
    let totalCount: Int
    let isNext: Bool
    let isCollectingCopies: Bool
    let activeShortcutText: String
    let isHovered: Bool
    let isDragging: Bool
    let arrivalToken: UUID?
    let arrivalIsUndo: Bool
    let coalesceEpoch: Int
    let actions: PasteQueueHUDRowActions

    static func == (lhs: PasteQueueHUDRowView, rhs: PasteQueueHUDRowView) -> Bool {
        lhs.snapshot == rhs.snapshot
            && lhs.position == rhs.position
            && lhs.totalCount == rhs.totalCount
            && lhs.isNext == rhs.isNext
            && lhs.isCollectingCopies == rhs.isCollectingCopies
            && lhs.activeShortcutText == rhs.activeShortcutText
            && lhs.isHovered == rhs.isHovered
            && lhs.isDragging == rhs.isDragging
            && lhs.arrivalToken == rhs.arrivalToken
            && lhs.arrivalIsUndo == rhs.arrivalIsUndo
            && lhs.coalesceEpoch == rhs.coalesceEpoch
            && lhs.actions === rhs.actions
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var thumbnail: CGImage?
    @State private var imageDimensions: CGSize?
    @State private var isRemoveHovered = false
    @State private var coalesceScale: CGFloat = 1.0
    @State private var tooltipAnchorView: NSView?
    @State private var tooltipOwnerID = UUID()

    private var entry: PasteStackEntry<ClipboardItem> { snapshot.entry }
    private var item: ClipboardItem { snapshot.entry.payload }

    private var primaryText: String {
        if let imageDimensions, item.itemType == .image {
            return PasteQueueHUDPreview.imageLabel(dimensions: imageDimensions)
        }
        return snapshot.primaryText
    }

    private var rowBackgroundColor: Color {
        if isDragging {
            return PasteStackColors.dragLiftedFill
        }
        if isNext {
            return isHovered ? PasteStackColors.rowActiveHoverFill : PasteStackColors.rowActiveFill
        }
        return isHovered ? SettingsColors.controlHover : .clear
    }

    private var primaryTextColor: Color {
        if isNext || isHovered || isDragging {
            return SettingsColors.textPrimary
        }
        return PasteStackColors.rowSecondaryText
    }

    private var rowAccessibilityLabel: String {
        var parts = [
            String.localizedStringWithFormat(
                NSLocalizedString("第 %lld 项，共 %lld 项：%@", comment: "HUD row accessibility label"),
                Int64(position),
                Int64(totalCount),
                primaryText
            )
        ]
        if isNext {
            parts.append(NSLocalizedString("下一条粘贴", comment: "HUD row next to paste"))
        }
        if entry.isEphemeral {
            parts.append(NSLocalizedString("不保存到剪贴板历史", comment: "Ephemeral item tooltip"))
        }
        return Self.accessibilityListFormatter.string(from: parts) ?? parts.joined(separator: ", ")
    }

    private var removeActionTitle: String {
        isCollectingCopies
            ? NSLocalizedString("从粘贴栈移除", comment: "Remove from stack")
            : NSLocalizedString("从队列移除", comment: "Remove from queue")
    }

    private var showsTrailingSlot: Bool {
        if isNext && !activeShortcutText.isEmpty {
            return true
        }
        return entry.isEphemeral || isHovered
    }

    var body: some View {
        #if DEBUG
        let _ = PasteQueueHUDMotion.debugBypassMemOptSnap ? PasteQueueHUDMotionTelemetry.shared.noteRowBodyEval() : ()
        #endif
        let shape = RoundedRectangle(cornerRadius: PasteQueueHUDMetrics.rowCornerRadius, style: .continuous)
        let strokeWidth: CGFloat = (contrast == .increased || differentiateWithoutColor) ? 1.0 : 0.5

        HStack(spacing: 0) {
            // Leading paste-tap region: isolated from trailing remove button so corner clicks on × never paste.
            HStack(spacing: 6) {
                Text(verbatim: "\(position)")
                    .font(.system(size: 11, weight: isNext ? .semibold : .medium).monospacedDigit())
                    .foregroundStyle(isNext ? PasteStackColors.accentInk : PasteStackColors.textMuted)
                    .frame(width: 16, alignment: .center)
                    .fixedSize()

                leadingTypeVisual

                Text(primaryText)
                    .font(previewFont)
                    .foregroundStyle(primaryTextColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(0)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .transaction { $0.animation = nil }
            .padding(.leading, 8)
            .padding(.trailing, showsTrailingSlot ? 6 : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                cancelPeekTooltip()
                actions.onPaste(entry.id)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(rowAccessibilityLabel)
            .accessibilityHint(NSLocalizedString("点按立即粘贴", comment: "HUD row accessibility hint"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                cancelPeekTooltip()
                actions.onPaste(entry.id)
            }
            .accessibilityAction(named: removeActionTitle) {
                cancelPeekTooltip()
                actions.onRemove(entry.id)
            }

            if showsTrailingSlot {
                trailingSlot
                    .padding(.trailing, 8)
                    .animation(
                        reduceMotion ? PasteQueueHUDMotion.reduceMotionCrossfade : (isHovered ? PasteQueueHUDMotion.hoverIn : PasteQueueHUDMotion.hoverOut),
                        value: isHovered
                    )
            }
        }
        .frame(height: PasteQueueHUDMetrics.rowHeight)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                shape.fill(rowBackgroundColor)

                if isNext || isDragging {
                    shape.strokeBorder(
                        PasteStackColors.rowActiveStroke,
                        lineWidth: strokeWidth
                    )
                }

                // Non-color spatial cue for Row #1 under Increase Contrast or Differentiate Without Color
                if isNext && (differentiateWithoutColor || contrast == .increased) {
                    HStack {
                        Capsule()
                            .fill(PasteStackColors.accentInk)
                            .frame(width: 2.5, height: 14)
                            .padding(.leading, 2)
                        Spacer(minLength: 0)
                    }
                }
            }
            .animation(
                reduceMotion ? PasteQueueHUDMotion.reduceMotionCrossfade : PasteQueueHUDMotion.rowPromote,
                value: isNext
            )
            .animation(
                reduceMotion ? PasteQueueHUDMotion.reduceMotionCrossfade : (isHovered ? PasteQueueHUDMotion.hoverIn : PasteQueueHUDMotion.hoverOut),
                value: isHovered
            )
        }
        .overlay {
            PasteStackRowArrivalOverlay(
                arrivalToken: arrivalToken,
                arrivalIsUndo: arrivalIsUndo,
                coalesceEpoch: coalesceEpoch
            )
        }
        .background {
            if isHovered && !isDragging {
                DeckTooltipAnchorView(anchorView: $tooltipAnchorView)
            }
        }
        .scaleEffect(coalesceScale)
        .contentShape(shape)
        .accessibilityElement(children: .contain)
        .onHover { hovering in
            actions.onHoverChanged(entry.id, hovering)
        }
        .onDisappear {
            cancelPeekTooltip()
        }
        .task(id: isHovered && !isDragging) {
            guard isHovered, !isDragging else {
                cancelPeekTooltip()
                return
            }
            #if DEBUG
            if MemOptIsolation.isActive { return }
            #endif
            guard PasteQueueHUDPreview.shouldShowPeekTooltip(for: item, primaryText: primaryText) else {
                return
            }

            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return
            }
            let previewTooltip = PasteQueueHUDPreview.tooltipText(for: item, imageDimensions: imageDimensions)
            guard !previewTooltip.isEmpty,
                  !Task.isCancelled,
                  !PasteQueueHUDController.shared.isDismissing,
                  let anchorView = tooltipAnchorView,
                  anchorView.window?.isVisible == true else {
                return
            }
            PasteQueueHUDController.activeTooltipOwnerID = tooltipOwnerID
            DeckPanelTooltipController.shared.show(
                text: previewTooltip,
                placement: .leading,
                ownerID: tooltipOwnerID,
                relativeTo: anchorView
            )
        }
        .task(id: entry.id) {
            guard item.itemType == .image, !item.isUnsupported, !item.isFigmaClipboard else { return }
            let result = await item.loadHistoryImageThumbnail(maxPixelSize: 88)
            guard !Task.isCancelled else { return }
            thumbnail = result?.image
            if let sourceSize = result?.sourceSize {
                imageDimensions = sourceSize
            } else {
                let dimensions = await item.loadHistoryImageDimensions()
                guard !Task.isCancelled else { return }
                imageDimensions = dimensions
            }
        }
        .task(id: coalesceEpoch) {
            guard coalesceEpoch > 0, !reduceMotion else {
                coalesceScale = 1.0
                return
            }
            defer {
                if Task.isCancelled {
                    withAnimation(PasteQueueHUDMotion.coalescePulseOut) {
                        coalesceScale = 1.0
                    }
                }
            }
            withAnimation(PasteQueueHUDMotion.coalescePulseIn) {
                coalesceScale = 1.015
            }
            do {
                try await Task.sleep(for: .milliseconds(75))
            } catch {
                return
            }
            withAnimation(PasteQueueHUDMotion.coalescePulseOut) {
                coalesceScale = 1.0
            }
        }
    }

    private var previewFont: Font {
        if item.itemType == .code || item.itemType == .color {
            return .system(size: 12, weight: isNext ? .medium : .regular, design: .monospaced)
        }
        return .system(size: isNext ? 12.5 : 12, weight: isNext ? .medium : .regular)
    }

    @ViewBuilder
    private var leadingTypeVisual: some View {
        if item.isUnsupported || item.isFigmaClipboard {
            Image(systemName: "square.on.square.dashed")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(PasteStackColors.textMuted)
                .frame(width: 14, height: 14)
        } else {
            switch item.itemType {
            case .image:
                let thumbShape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                Group {
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 2)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            SettingsColors.surfaceVariant
                            Image(systemName: "photo")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(PasteStackColors.textMuted)
                        }
                    }
                }
                .frame(width: 22, height: 22)
                .clipShape(thumbShape)
                .overlay(thumbShape.strokeBorder(SettingsColors.menuHairline, lineWidth: 0.5))

            case .file:
                if let icon = snapshot.fileIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "doc.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PasteStackColors.textSecondary)
                        .frame(width: 16, height: 16)
                }

            case .color:
                if let nsColor = item.colorValue {
                    Circle()
                        .fill(Color(nsColor: nsColor))
                        .frame(width: 12, height: 12)
                        .overlay(
                            Circle()
                                .strokeBorder(Const.adaptiveGray(0.25, darkOpacity: 0.35), lineWidth: 0.5)
                        )
                }

            case .url:
                Image(systemName: "link")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(PasteStackColors.textMuted)
                    .frame(width: 14, height: 14)

            case .text, .richText, .code:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var trailingSlot: some View {
        if isNext && !activeShortcutText.isEmpty {
            HStack(spacing: 4) {
                if entry.isEphemeral {
                    ephemeralBadge
                }

                ZStack(alignment: .trailing) {
                    Text(activeShortcutText)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(PasteStackColors.accentInk)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 5)
                        .frame(height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(PasteStackColors.keycapFill)
                        )
                        .overlay {
                            if contrast == .increased {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(PasteStackColors.rowActiveStroke, lineWidth: 1.0)
                            }
                        }
                        .opacity(isHovered ? 0 : 1)
                        .scaleEffect((isHovered && !reduceMotion) ? 0.94 : 1.0)
                        .allowsHitTesting(false)

                    removeRowButton
                        .opacity(isHovered ? 1 : 0)
                        .scaleEffect((isHovered || reduceMotion) ? 1.0 : 0.92)
                        .allowsHitTesting(isHovered)
                        .accessibilityHidden(!isHovered)
                }
                .frame(minWidth: 22, alignment: .trailing)
            }
        } else {
            ZStack(alignment: .trailing) {
                if entry.isEphemeral {
                    ephemeralBadge
                        .opacity(isHovered ? 0 : 1)
                        .scaleEffect((isHovered && !reduceMotion) ? 0.92 : 1.0)
                        .allowsHitTesting(!isHovered)
                }

                if isHovered {
                    removeRowButton
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                }
            }
            .frame(minWidth: isHovered ? 22 : 14, alignment: .trailing)
        }
    }

    private var ephemeralBadge: some View {
        Image(systemName: "eye.slash")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(PasteStackColors.textMuted)
            .help(NSLocalizedString("不保存到剪贴板历史", comment: "Ephemeral item tooltip"))
            .accessibilityHidden(true)
    }

    private var removeRowButton: some View {
        Button {
            cancelPeekTooltip()
            actions.onRemove(entry.id)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(isRemoveHovered ? SettingsColors.textPrimary : PasteStackColors.textSecondary)
                .frame(width: 18, height: 18)
                .background(
                    Circle()
                        .fill(isRemoveHovered ? SettingsColors.controlPressed : .clear)
                )
                .frame(width: 22, height: PasteQueueHUDMetrics.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isRemoveHovered = $0 }
        .help(removeActionTitle)
        .accessibilityLabel(
            String.localizedStringWithFormat(
                NSLocalizedString("移除第 %lld 项", comment: "Remove item accessibility label"),
                Int64(position)
            )
        )
    }

    private func cancelPeekTooltip() {
        DeckPanelTooltipController.hideIfInitialized(ownerID: tooltipOwnerID)
        if PasteQueueHUDController.activeTooltipOwnerID == tooltipOwnerID {
            PasteQueueHUDController.activeTooltipOwnerID = nil
        }
    }
}

/// Single-shot 350ms warm-orange peripheral arrival sweep + 200ms coalesced double-⌘C pulse.
/// Runs exclusively on row arrival or coalesce; retains zero timers when idle.
struct PasteStackRowArrivalOverlay: View {
    let arrivalToken: UUID?
    let arrivalIsUndo: Bool
    let coalesceEpoch: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var sweepOpacity: Double = 0
    @State private var sheenProgress: CGFloat = -0.65
    @State private var pulseOpacity: Double = 0

    var body: some View {
        #if DEBUG
        let _ = PasteQueueHUDMotion.debugBypassMemOptSnap ? PasteQueueHUDMotionTelemetry.shared.noteRowBodyEval() : ()
        #endif
        let shape = RoundedRectangle(cornerRadius: PasteQueueHUDMetrics.rowCornerRadius, style: .continuous)
        let basePeak: Double = (colorScheme == .dark ? 0.28 : 0.24) + (contrast == .increased ? 0.08 : 0)
        let peakFill: Double = arrivalIsUndo ? (basePeak * 0.65) : basePeak

        ZStack {
            shape
                .fill(PasteStackColors.accentDot.opacity(peakFill * sweepOpacity))

            if !reduceMotion && !arrivalIsUndo && sweepOpacity > 0.001 {
                let rowWidth = PasteQueueHUDMetrics.width - PasteQueueHUDMetrics.horizontalInset * 2
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: PasteStackColors.accentDot.opacity(colorScheme == .dark ? 0.34 : 0.24), location: 0.45),
                        .init(color: Color.white.opacity(colorScheme == .dark ? 0.14 : 0.22), location: 0.55),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: rowWidth * 0.65)
                .offset(x: sheenProgress * rowWidth)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipShape(shape)
                .opacity(sweepOpacity)
            }

            shape
                .fill(PasteStackColors.accentDot.opacity(0.14 * pulseOpacity))
        }
        .allowsHitTesting(false)
        .task(id: arrivalToken) {
            guard arrivalToken != nil else {
                if sweepOpacity > 0 {
                    withAnimation(PasteQueueHUDMotion.arrivalSweepDecay) {
                        sweepOpacity = 0.0
                    }
                }
                return
            }
            #if DEBUG
            if MemOptIsolation.isActive && !PasteQueueHUDMotion.debugBypassMemOptSnap { return }
            #endif
            defer {
                if Task.isCancelled {
                    withAnimation(PasteQueueHUDMotion.arrivalSweepDecay) {
                        sweepOpacity = 0.0
                    }
                }
            }
            sheenProgress = -0.65
            if reduceMotion || arrivalIsUndo {
                let attackMs: UInt64 = arrivalIsUndo ? 70 : 100
                let decayDuration: TimeInterval = arrivalIsUndo ? 0.17 : 0.20
                withAnimation(.easeOut(duration: Double(attackMs) / 1000.0)) {
                    sweepOpacity = 1.0
                }
                do {
                    try await Task.sleep(for: .milliseconds(attackMs))
                } catch {
                    return
                }
                withAnimation(.easeOut(duration: decayDuration)) {
                    sweepOpacity = 0.0
                }
            } else {
                withAnimation(PasteQueueHUDMotion.arrivalSweepAttack) {
                    sweepOpacity = 1.0
                }
                withAnimation(.timingCurve(0.16, 1.0, 0.3, 1.0, duration: 0.35)) {
                    sheenProgress = 1.15
                }
                do {
                    try await Task.sleep(for: .milliseconds(70))
                } catch {
                    return
                }
                withAnimation(PasteQueueHUDMotion.arrivalSweepDecay) {
                    sweepOpacity = 0.0
                }
            }
        }
        .task(id: coalesceEpoch) {
            guard coalesceEpoch > 0 else {
                if pulseOpacity > 0 {
                    withAnimation(PasteQueueHUDMotion.coalescePulseOut) {
                        pulseOpacity = 0.0
                    }
                }
                return
            }
            #if DEBUG
            if MemOptIsolation.isActive && !PasteQueueHUDMotion.debugBypassMemOptSnap { return }
            #endif
            defer {
                if Task.isCancelled {
                    withAnimation(PasteQueueHUDMotion.coalescePulseOut) {
                        pulseOpacity = 0.0
                    }
                }
            }
            withAnimation(PasteQueueHUDMotion.coalescePulseIn) {
                pulseOpacity = 1.0
            }
            do {
                try await Task.sleep(for: .milliseconds(75))
            } catch {
                return
            }
            withAnimation(PasteQueueHUDMotion.coalescePulseOut) {
                pulseOpacity = 0.0
            }
        }
    }
}
