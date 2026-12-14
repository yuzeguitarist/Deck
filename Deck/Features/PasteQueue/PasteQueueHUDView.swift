// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Isolated scale carrier so 120Hz entrance/dismissal scale ticks never invalidate `PasteQueueHUDView`'s row list.
@Observable
final class PasteQueueHUDScaleState {
    var scale: CGFloat = 1.0
}

private struct PasteQueueHUDScaleEffectModifier: ViewModifier {
    let scaleState: PasteQueueHUDScaleState

    func body(content: Content) -> some View {
        content.scaleEffect(scaleState.scale, anchor: .bottom)
    }
}

/// Snapshot view model driving `PasteQueueHUDView` without per-row observation of global service state.
@Observable
final class PasteQueueHUDViewModel {
    var entries: [PasteStackEntry<ClipboardItem>] = []
    var isCollectingCopies: Bool = false
    var order: PasteStackOrder = .oldestFirst
    var forcePlainText: Bool = false
    var canUndoLastPaste: Bool = false
    var canPasteAllText: Bool = false
    var footerToast: PasteQueueFooterToast?
    var isShowingDoneConfirmation: Bool = false
    var lastArrivalEntryID: UUID?
    var lastArrivalIsUndo: Bool = false
    var coalescePulseEntryID: UUID?
    var coalescePulseEpoch: Int = 0
    var listPinAlignment: Alignment = .top
    var lastRemovedViaDiscard: Bool = false
    var isRapidFire: Bool = false
    var openEpoch: Int = 0
    /// Driven 1:1 by `PasteQueueHUDWindowAnimator` inside an isolated `@Observable` carrier so
    /// 120Hz entrance/dismissal scale ticks never re-evaluate the HUD row list.
    @ObservationIgnored let scaleState = PasteQueueHUDScaleState()

    var displayState: PasteQueueHUDDisplayState {
        if isShowingDoneConfirmation {
            return .completedDone
        }
        if !entries.isEmpty {
            return .items(count: entries.count)
        }
        return .emptyReady
    }

    /// Synchronously releases all `ClipboardItem` references and transient state from RAM.
    func clearImmediately() {
        entries.removeAll()
        footerToast = nil
        isShowingDoneConfirmation = false
        lastArrivalEntryID = nil
        lastArrivalIsUndo = false
        coalescePulseEntryID = nil
        canUndoLastPaste = false
        canPasteAllText = false
        lastRemovedViaDiscard = false
        isRapidFire = false
        scaleState.scale = 1.0
    }
}

// MARK: - Coordinate & Scroll Preference Keys

struct PasteQueueHUDInteractiveRectsKey: PreferenceKey {
    static var defaultValue: [CGRect] { [] }
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

private struct PasteQueueScrollMetrics: Equatable {
    var minY: CGFloat = 0
    var contentHeight: CGFloat = 0
}

private struct PasteQueueScrollMetricsKey: PreferenceKey {
    static var defaultValue: PasteQueueScrollMetrics { PasteQueueScrollMetrics() }
    static func reduce(value: inout PasteQueueScrollMetrics, nextValue: () -> PasteQueueScrollMetrics) {
        value = nextValue()
    }
}

private struct PasteQueueScrollEdgeFade: Equatable {
    var topBucket: Int = 0
    var bottomBucket: Int = 0

    var topProgress: CGFloat { CGFloat(topBucket) / 50.0 }
    var bottomProgress: CGFloat { CGFloat(bottomBucket) / 50.0 }
}

private struct RowReorderDragState: Equatable {
    var entryID: UUID?
    var translationY: CGFloat = 0
    var insertionIndex: Int?
}

/// Non-observable reference tracker recording which row actually entered a vertical lift,
/// avoiding SwiftUI state mutation inside `.updating` while blocking diagonal swipes on `.onEnded`.
private final class RowReorderLiftTracker {
    var liftedEntryID: UUID?
}

struct PasteQueueHUDPillButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect((configuration.isPressed && !reduceMotion) ? 0.95 : 1.0)
            .animation(reduceMotion ? nil : PasteQueueHUDMotion.pressDown, value: configuration.isPressed)
    }
}

// MARK: - Unified Paste Stack / Queue Mode HUD View

struct PasteQueueHUDView: View {
    static let rootSpace = "pasteQueueHUDRoot"
    private static let scrollSpace = "pasteQueueHUDScroll"

    @Bindable var viewModel: PasteQueueHUDViewModel
    var onInteractiveRectsChanged: (([CGRect]) -> Void)?

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var hoveredEntryID: UUID?
    @State var isHUDHovered = false
    @State private var isOrderHovered = false
    @State private var isPlainTextHovered = false
    @State private var isCloseHovered = false
    @State var isUndoHovered = false
    @State var isPasteAllHovered = false
    @State var isIdleCloseHovered = false

    @State private var readyDotScale: CGFloat = 1.0
    @State private var readyDotOpacity: Double = 1.0
    @State private var doneCheckScale: CGFloat = 1.0
    @State private var doneCheckOpacity: Double = 1.0

    @State private var scrollEdgeFade = PasteQueueScrollEdgeFade()
    @State private var hasReportedScrollMetrics = false
    @State private var overflowFlashOpacity: Double = 0

    // P1 vertical drag-to-reorder state (GestureState auto-resets on any SwiftUI cancellation or row removal)
    @GestureState private var rowDrag = RowReorderDragState()
    @State private var rowReorderLiftTracker = RowReorderLiftTracker()

    var body: some View {
        // Observe live shortcut changes directly at root so Settings edits reflect immediately on Row #1 & Footer.
        let service = PasteQueueService.shared
        let activeShortcutText = service.activePasteShortcutDisplayString
        let queueShortcutText = service.cachedQueuePasteShortcut.displayString
        let isInterceptingCmdV = service.isPasteStackInterceptingCommandV
        let displayState = viewModel.displayState
        let shape = RoundedRectangle(cornerRadius: PasteQueueHUDMetrics.outerCornerRadius, style: .continuous)

        Group {
            switch displayState {
            case .completedDone:
                doneConfirmationBand
                    .transition(.opacity)
            case .emptyReady:
                emptyReadyBand
                    .contextMenu {
                        hudContextMenuItems
                    }
                    .transition(.opacity)
            case .items:
                populatedStackBody(
                    activeShortcutText: activeShortcutText,
                    queueShortcutText: queueShortcutText,
                    isInterceptingCmdV: isInterceptingCmdV
                )
                .contextMenu {
                    hudContextMenuItems
                }
                .transition(.opacity)
            }
        }
        .frame(width: PasteQueueHUDMetrics.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: Self.rootSpace)
        .modifier(PopupGlass(cornerRadius: PasteQueueHUDMetrics.outerCornerRadius))
        .overlay {
            if contrast == .increased {
                shape.strokeBorder(PasteStackColors.outerHighContrastStroke, lineWidth: 1.0)
            }
        }
        .modifier(PasteQueueHUDScaleEffectModifier(scaleState: viewModel.scaleState))
        .onPreferenceChange(PasteQueueHUDInteractiveRectsKey.self) { rects in
            onInteractiveRectsChanged?(rects)
        }
        .onHover { hovering in
            isHUDHovered = hovering
            if hovering {
                PasteQueueService.shared.noteHUDInteraction()
            } else {
                hoveredEntryID = nil
            }
        }
        .onChange(of: viewModel.openEpoch) { _, _ in
            resetTransientInteractionState()
        }
        .onChange(of: rowDrag.entryID) { oldID, newID in
            if oldID == nil && newID != nil {
                hoveredEntryID = nil
                NSCursor.closedHand.set()
            } else if oldID != nil && newID == nil {
                rowReorderLiftTracker.liftedEntryID = nil
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            resetTransientInteractionState()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(hudAccessibilityTitle)
        .accessibilityValue(hudAccessibilityValue)
    }

    // MARK: - State A: Empty Ready Band (40 pt)

    private var emptyReadyBand: some View {
        let readyStateID: String = {
            switch viewModel.footerToast {
            case .skippedPrivate: return "ready-skipped-private"
            case .idleReminder: return "ready-idle-reminder"
            default: return "ready-default"
            }
        }()

        return HStack(spacing: 6) {
            Group {
                if viewModel.footerToast == .skippedPrivate {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PasteStackColors.textMuted)
                } else if differentiateWithoutColor {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PasteStackColors.accentInk)
                } else {
                    ZStack {
                        Circle()
                            .fill(PasteStackColors.accentDot.opacity(0.18))
                            .frame(width: 11, height: 11)
                        Circle()
                            .fill(PasteStackColors.accentDot)
                            .frame(width: 7, height: 7)
                    }
                    .scaleEffect(readyDotScale)
                    .opacity(readyDotOpacity)
                }
            }
            .frame(width: 16, height: 16)

            Group {
                if viewModel.footerToast == .skippedPrivate {
                    Text(NSLocalizedString("已跳过私密内容", comment: "Skipped private item toast"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PasteStackColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else if viewModel.footerToast == .idleReminder {
                    Text(NSLocalizedString("空闲中 · 仍在收集", comment: "Idle reminder footer text"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PasteStackColors.accentInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    HStack(spacing: 8) {
                        Text(NSLocalizedString("粘贴栈", comment: "Paste Stack"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(SettingsColors.textPrimary)
                            .lineLimit(1)

                        Text(NSLocalizedString("按 ⌘C 复制", comment: "Copy with Cmd+C hint"))
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(PasteStackColors.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
            .id(readyStateID)
            .transition(reduceMotion ? .opacity : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 4)),
                removal: .opacity.combined(with: .offset(y: -4))
            ))

            Spacer(minLength: 4)

            if viewModel.footerToast == .idleReminder {
                idleCloseChip
            } else {
                if viewModel.footerToast == nil && viewModel.canUndoLastPaste {
                    readyUndoButton
                }
                closeHUDButton
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 9)
        .frame(minHeight: PasteQueueHUDMetrics.emptyReadyHeight, maxHeight: .infinity, alignment: .center)
        .animation(
            reduceMotion ? PasteQueueHUDMotion.reduceMotionCrossfade : PasteQueueHUDMotion.toastSwap,
            value: readyStateID
        )
        .task(id: viewModel.openEpoch) {
            guard !reduceMotion else {
                readyDotScale = 1.0
                readyDotOpacity = 1.0
                return
            }
            #if DEBUG
            if MemOptIsolation.isActive { return }
            #endif
            readyDotScale = 0.85
            readyDotOpacity = 0.45
            withAnimation(PasteQueueHUDMotion.readyBreath) {
                readyDotScale = 1.0
                readyDotOpacity = 1.0
            }
        }
    }

    // MARK: - State E: Completion Confirmation Band (40 pt)

    private var doneConfirmationBand: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PasteStackColors.doneAccent)
                .scaleEffect(doneCheckScale)
                .opacity(doneCheckOpacity)
                .frame(width: 16, height: 16)

            Text(NSLocalizedString("完成", comment: "Done"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SettingsColors.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: PasteQueueHUDMetrics.completedDoneHeight, maxHeight: .infinity, alignment: .center)
        .task {
            guard !reduceMotion else {
                doneCheckScale = 1.0
                doneCheckOpacity = 1.0
                return
            }
            #if DEBUG
            if MemOptIsolation.isActive { return }
            #endif
            doneCheckScale = 0.78
            doneCheckOpacity = 0.0
            withAnimation(.spring(duration: 0.20, bounce: 0.0)) {
                doneCheckScale = 1.0
                doneCheckOpacity = 1.0
            }
        }
    }

    // MARK: - States B / C / D: Populated Stack Body (102..294 pt)

    private func populatedStackBody(
        activeShortcutText: String,
        queueShortcutText: String,
        isInterceptingCmdV: Bool
    ) -> some View {
        VStack(spacing: 0) {
            headerBar
            listViewport(activeShortcutText: activeShortcutText)
            footerBar(
                queueShortcutText: queueShortcutText,
                isInterceptingCmdV: isInterceptingCmdV
            )
        }
    }

    // MARK: - Header (36 pt)

    private var headerBar: some View {
        HStack(spacing: 6) {
            Image(systemName: viewModel.isCollectingCopies ? "square.stack.3d.up.fill" : "list.number")
                .font(.system(size: 12.5, weight: viewModel.isCollectingCopies ? .medium : .semibold))
                .foregroundStyle(PasteStackColors.accentInk)
                .frame(width: 16, height: 16)

            HStack(spacing: 4) {
                Text(headerTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(verbatim: "· \(viewModel.entries.count)")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .contentTransition(.numericText(value: Double(viewModel.entries.count)))
                    .foregroundStyle(PasteStackColors.textSecondary)
                    .fixedSize()
            }

            Spacer(minLength: 4)

            HStack(spacing: Const.space4) {
                orderTogglePill
                plainTextTogglePill
                closeHUDButton
            }
        }
        .padding(.top, 7)
        .padding(.bottom, 7)
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .frame(height: PasteQueueHUDMetrics.headerHeight)
    }

    private var headerTitle: String {
        viewModel.isCollectingCopies
            ? NSLocalizedString("粘贴栈", comment: "Paste Stack")
            : NSLocalizedString("队列", comment: "Queue compact HUD header")
    }

    private var orderTogglePill: some View {
        let isNewest = viewModel.order == .newestFirst
        let labelText = isNewest
            ? NSLocalizedString("倒序", comment: "Newest first order pill")
            : NSLocalizedString("顺序", comment: "Oldest first order pill")

        return Button {
            withAnimation(reduceMotion ? PasteQueueHUDMotion.reduceMotionCrossfade : PasteQueueHUDMotion.orderReverse) {
                PasteQueueService.shared.toggleOrder()
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: (reduceMotion && isNewest) ? "arrow.up" : "arrow.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .rotationEffect(.degrees((!reduceMotion && isNewest) ? 180 : 0))
                    .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.0), value: isNewest)

                Text(labelText)
                    .font(.system(size: 10.5, weight: .medium))
                    .contentTransition(.opacity)
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(isOrderHovered ? SettingsColors.textPrimary : PasteStackColors.textSecondary)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(
                Capsule()
                    .fill(isOrderHovered ? SettingsColors.controlPressed : SettingsColors.surfaceVariant)
            )
        }
        .buttonStyle(PasteQueueHUDPillButtonStyle())
        .onHover { isOrderHovered = $0 }
        .reportHUDInteractiveRect(in: Self.rootSpace)
        .help(NSLocalizedString("切换粘贴顺序", comment: "Reverse paste order tooltip"))
        .accessibilityLabel(NSLocalizedString("粘贴顺序", comment: "Paste order accessibility label"))
        .accessibilityValue(labelText)
    }

    private var plainTextTogglePill: some View {
        let isOn = viewModel.forcePlainText
        let strokeWidth: CGFloat = (contrast == .increased || differentiateWithoutColor) ? 1.0 : 0.5

        return Button {
            withAnimation(reduceMotion ? PasteQueueHUDMotion.reduceMotionCrossfade : PasteQueueHUDMotion.pillToggle) {
                PasteQueueService.shared.togglePlainText()
            }
        } label: {
            Text("Aa")
                .font(.system(size: 10.5, weight: isOn ? .semibold : .medium))
                .underline(isOn && differentiateWithoutColor)
                .foregroundStyle(
                    isOn
                        ? PasteStackColors.accentInk
                        : (isPlainTextHovered ? SettingsColors.textPrimary : PasteStackColors.textSecondary)
                )
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .frame(minWidth: 26)
                .frame(height: 22)
                .background(
                    Capsule()
                        .fill(
                            isOn
                                ? PasteStackColors.rowActiveFill
                                : (isPlainTextHovered ? SettingsColors.controlPressed : SettingsColors.surfaceVariant)
                        )
                )
                .overlay {
                    if isOn {
                        Capsule()
                            .strokeBorder(PasteStackColors.rowActiveStroke, lineWidth: strokeWidth)
                    }
                }
        }
        .buttonStyle(PasteQueueHUDPillButtonStyle())
        .onHover { isPlainTextHovered = $0 }
        .reportHUDInteractiveRect(in: Self.rootSpace)
        .help(NSLocalizedString("纯文本模式", comment: "Plain text mode tooltip"))
        .accessibilityLabel(NSLocalizedString("以纯文本粘贴", comment: "Paste as plain text"))
        .accessibilityValue(isOn ? NSLocalizedString("已开启", comment: "Accessibility state On") : NSLocalizedString("已关闭", comment: "Accessibility state Off"))
    }

    private var closeHUDButton: some View {
        let tooltip = viewModel.isCollectingCopies
            ? NSLocalizedString("关闭粘贴栈", comment: "Close Paste Stack")
            : NSLocalizedString("退出队列模式", comment: "Exit Queue Mode")

        return Button {
            PasteQueueService.shared.closeQueue(style: .earlyManual)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(isCloseHovered ? SettingsColors.textPrimary : PasteStackColors.textSecondary)
                .frame(width: 22, height: 22)
                .background(
                    Circle()
                        .fill(isCloseHovered ? SettingsColors.controlHover : .clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(PasteQueueHUDPillButtonStyle())
        .onHover { isCloseHovered = $0 }
        .reportHUDInteractiveRect(in: Self.rootSpace)
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }

    // MARK: - List Viewport (32..224 pt, Persistent ScrollView + Dynamic Pin Alignment + Overflow Peek Mask)

    private func listViewport(activeShortcutText: String) -> some View {
        let count = viewModel.entries.count
        let isScrollable = count > PasteQueueHUDMetrics.maxVisibleRows
        let unclampedContentHeight = CGFloat(count) * PasteQueueHUDMetrics.rowHeight
            + CGFloat(max(0, count - 1)) * PasteQueueHUDMetrics.rowSpacing
        let sixRowsHeight = CGFloat(PasteQueueHUDMetrics.maxVisibleRows) * PasteQueueHUDMetrics.rowHeight
            + CGFloat(PasteQueueHUDMetrics.maxVisibleRows - 1) * PasteQueueHUDMetrics.rowSpacing

        return GeometryReader { viewportProxy in
            let liveViewportHeight = max(1, viewportProxy.size.height)
            let defaultBottomProgress: CGFloat = (isScrollable && unclampedContentHeight > liveViewportHeight + 2) ? 1.0 : 0.0
            let topProgress: CGFloat = isScrollable ? scrollEdgeFade.topProgress : 0.0
            let bottomProgress: CGFloat = isScrollable
                ? (hasReportedScrollMetrics ? scrollEdgeFade.bottomProgress : defaultBottomProgress)
                : 0.0
            let topStop = min(0.30, 14.0 / liveViewportHeight)
            let bottomStop = min(0.95, max(0.70, sixRowsHeight / liveViewportHeight))
            let midBottomStop = min(0.985, bottomStop + (1.0 - bottomStop) * 0.62)

            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView(.vertical, showsIndicators: false) {
                        rowsStack(activeShortcutText: activeShortcutText)
                            .background(
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: PasteQueueScrollMetricsKey.self,
                                        value: PasteQueueScrollMetrics(
                                            minY: geo.frame(in: .named(Self.scrollSpace)).minY,
                                            contentHeight: geo.size.height
                                        )
                                    )
                                }
                            )
                            .frame(
                                maxWidth: .infinity,
                                minHeight: liveViewportHeight,
                                alignment: isScrollable ? .top : viewModel.listPinAlignment
                            )
                    }
                    .scrollDisabled(!isScrollable)
                    .coordinateSpace(name: Self.scrollSpace)
                    .onPreferenceChange(PasteQueueScrollMetricsKey.self) { metrics in
                        // Read live viewModel state instead of closure-captured locals (SwiftUI may reuse
                        // preference closures mounted while count <= maxVisibleRows).
                        let liveCount = viewModel.entries.count
                        let liveScrollable = liveCount > PasteQueueHUDMetrics.maxVisibleRows
                        let liveUnclampedHeight = CGFloat(liveCount) * PasteQueueHUDMetrics.rowHeight
                            + CGFloat(max(0, liveCount - 1)) * PasteQueueHUDMetrics.rowSpacing
                        let liveTargetViewport = max(1, PasteQueueHUDMetrics.listHeight(for: liveCount))
                        let measuredContentHeight = metrics.contentHeight > 0 ? metrics.contentHeight : liveUnclampedHeight
                        let scrollOffset = liveScrollable ? max(0, -metrics.minY) : 0
                        let maxOffset = liveScrollable ? max(0, measuredContentHeight - liveTargetViewport) : 0
                        let rawTop: CGFloat = liveScrollable ? smoothstep((scrollOffset - 2) / 12) : 0
                        let rawBottom: CGFloat = (liveScrollable && maxOffset > 2) ? smoothstep((maxOffset - scrollOffset) / 12) : 0
                        let quantized = PasteQueueScrollEdgeFade(
                            topBucket: Int((rawTop * 50).rounded()),
                            bottomBucket: Int((rawBottom * 50).rounded())
                        )
                        if !hasReportedScrollMetrics {
                            hasReportedScrollMetrics = true
                        }
                        if quantized != scrollEdgeFade {
                            scrollEdgeFade = quantized
                        }
                    }
                    .onChange(of: isScrollable) { _, nowScrollable in
                        hasReportedScrollMetrics = false
                        if !nowScrollable && scrollEdgeFade != PasteQueueScrollEdgeFade() {
                            scrollEdgeFade = PasteQueueScrollEdgeFade()
                        }
                    }
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(1.0 - topProgress), location: 0.0),
                                .init(color: .black, location: topStop),
                                .init(color: .black, location: bottomStop),
                                .init(color: .black.opacity(1.0 - bottomProgress * 0.42), location: midBottomStop),
                                .init(color: .black.opacity(1.0 - bottomProgress), location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .onChange(of: viewModel.order) { _, _ in
                        guard let firstID = viewModel.entries.first?.id else { return }
                        withAnimation(reduceMotion ? nil : PasteQueueHUDMotion.orderReverse) {
                            proxy.scrollTo(firstID, anchor: .top)
                        }
                    }
                    .onChange(of: viewModel.lastArrivalEntryID) { _, newID in
                        guard let newID,
                              viewModel.entries.count > PasteQueueHUDMetrics.maxVisibleRows,
                              viewModel.order == .newestFirst || viewModel.lastArrivalIsUndo else { return }
                        withAnimation(reduceMotion ? nil : PasteQueueHUDMotion.rowInsert) {
                            proxy.scrollTo(newID, anchor: .top)
                        }
                    }

                    // Peripheral confirmation flash at bottom overflow edge when capturing offscreen in Oldest First
                    if overflowFlashOpacity > 0.001 {
                        LinearGradient(
                            colors: [.clear, PasteStackColors.accentDot.opacity(overflowFlashOpacity)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 18)
                        .allowsHitTesting(false)
                    }
                }
                .task(id: viewModel.lastArrivalEntryID) {
                    guard viewModel.lastArrivalEntryID != nil,
                          viewModel.entries.count > PasteQueueHUDMetrics.maxVisibleRows,
                          viewModel.order == .oldestFirst,
                          !viewModel.lastArrivalIsUndo else {
                        if overflowFlashOpacity > 0 {
                            withAnimation(.easeOut(duration: 0.14)) {
                                overflowFlashOpacity = 0.0
                            }
                        }
                        return
                    }
                    #if DEBUG
                    if MemOptIsolation.isActive { return }
                    #endif
                    defer {
                        if Task.isCancelled {
                            withAnimation(.easeOut(duration: 0.14)) {
                                overflowFlashOpacity = 0.0
                            }
                        }
                    }
                    withAnimation(.easeOut(duration: 0.08)) {
                        overflowFlashOpacity = 0.22
                    }
                    do {
                        try await Task.sleep(for: .milliseconds(80))
                    } catch {
                        return
                    }
                    withAnimation(.easeOut(duration: 0.18)) {
                        overflowFlashOpacity = 0.0
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: viewModel.listPinAlignment)
        .clipped()
    }

    private func rowsStack(activeShortcutText: String) -> some View {
        let count = viewModel.entries.count
        return VStack(spacing: PasteQueueHUDMetrics.rowSpacing) {
            ForEach(Array(viewModel.entries.enumerated()), id: \.element.id) { index, entry in
                let isDraggingThisRow = rowDrag.entryID == entry.id
                let showInsertionAbove = rowDrag.insertionIndex == index && rowDrag.entryID != nil && !isDraggingThisRow && (draggingSourceIndex ?? index) > index
                let showInsertionBelow = rowDrag.insertionIndex == index && rowDrag.entryID != nil && !isDraggingThisRow && (draggingSourceIndex ?? index) < index

                PasteQueueHUDRowView(
                    entry: entry,
                    position: index + 1,
                    totalCount: count,
                    isNext: index == 0,
                    isCollectingCopies: viewModel.isCollectingCopies,
                    activeShortcutText: index == 0 ? activeShortcutText : "",
                    isHovered: hoveredEntryID == entry.id && rowDrag.entryID == nil,
                    isDragging: isDraggingThisRow,
                    arrivalToken: viewModel.lastArrivalEntryID == entry.id ? entry.id : nil,
                    arrivalIsUndo: viewModel.lastArrivalIsUndo,
                    coalesceEpoch: viewModel.coalescePulseEntryID == entry.id ? viewModel.coalescePulseEpoch : 0,
                    onPaste: {
                        PasteQueueService.shared.pasteEntry(id: entry.id)
                    },
                    onRemove: {
                        withAnimation(rowExitAnimation) {
                            PasteQueueService.shared.removeEntry(id: entry.id)
                        }
                    },
                    onHoverChanged: { hovering in
                        if hovering {
                            hoveredEntryID = entry.id
                        } else if hoveredEntryID == entry.id {
                            hoveredEntryID = nil
                        }
                    }
                )
                .id(entry.id)
                .scaleEffect((isDraggingThisRow && !reduceMotion) ? 1.015 : 1.0)
                .shadow(
                    color: isDraggingThisRow ? Color.black.opacity(0.18) : .clear,
                    radius: isDraggingThisRow ? 8 : 0,
                    y: isDraggingThisRow ? 3 : 0
                )
                .offset(y: isDraggingThisRow ? rowDrag.translationY : 0)
                .zIndex(isDraggingThisRow ? 10 : 0)
                .overlay(alignment: .top) {
                    if showInsertionAbove {
                        Capsule()
                            .fill(PasteStackColors.accentInk)
                            .frame(height: 2)
                            .padding(.horizontal, 4)
                            .offset(y: -1)
                    }
                }
                .overlay(alignment: .bottom) {
                    if showInsertionBelow {
                        Capsule()
                            .fill(PasteStackColors.accentInk)
                            .frame(height: 2)
                            .padding(.horizontal, 4)
                            .offset(y: 1)
                    }
                }
                .gesture(rowReorderGesture(for: entry))
                .transition(rowTransition)
            }
        }
        .padding(.horizontal, PasteQueueHUDMetrics.horizontalInset)
        .animation(
            reduceMotion ? PasteQueueHUDMotion.reduceMotionCrossfade : PasteQueueHUDMotion.rowInsert,
            value: viewModel.entries.map(\.id)
        )
    }

    private var draggingSourceIndex: Int? {
        guard let draggingEntryID = rowDrag.entryID else { return nil }
        return viewModel.entries.firstIndex { $0.id == draggingEntryID }
    }

    private func resetTransientInteractionState() {
        hoveredEntryID = nil
        isHUDHovered = false
        isOrderHovered = false
        isPlainTextHovered = false
        isCloseHovered = false
        isUndoHovered = false
        isPasteAllHovered = false
        isIdleCloseHovered = false
        hasReportedScrollMetrics = false
        scrollEdgeFade = PasteQueueScrollEdgeFade()
        rowReorderLiftTracker.liftedEntryID = nil
    }

    private func rowReorderGesture(for entry: PasteStackEntry<ClipboardItem>) -> some Gesture {
        DragGesture(minimumDistance: PasteQueueHUDMotion.rowReorderDeadZone, coordinateSpace: .named(Self.rootSpace))
            .updating($rowDrag) { value, state, transaction in
                guard viewModel.entries.count >= 2,
                      let currentIndex = viewModel.entries.firstIndex(where: { $0.id == entry.id }) else {
                    rowReorderLiftTracker.liftedEntryID = nil
                    state = RowReorderDragState()
                    return
                }
                let dy = value.translation.height
                if state.entryID == nil {
                    guard abs(dy) >= PasteQueueHUDMotion.rowReorderDeadZone,
                          abs(dy) > abs(value.translation.width) else { return }
                    rowReorderLiftTracker.liftedEntryID = entry.id
                    transaction.animation = reduceMotion ? nil : PasteQueueHUDMotion.dragLift
                }
                guard state.entryID == nil || state.entryID == entry.id else { return }
                let stride = PasteQueueHUDMetrics.rowHeight + PasteQueueHUDMetrics.rowSpacing
                let minDY = -CGFloat(currentIndex) * stride
                let maxDY = CGFloat(viewModel.entries.count - 1 - currentIndex) * stride
                let clampedDY = min(max(dy, minDY), maxDY)
                let deltaSlots = Int((clampedDY / stride).rounded())
                let clampedTarget = max(0, min(viewModel.entries.count - 1, currentIndex + deltaSlots))
                state = RowReorderDragState(
                    entryID: entry.id,
                    translationY: clampedDY,
                    insertionIndex: clampedTarget
                )
            }
            .onEnded { value in
                let wasLifted = rowReorderLiftTracker.liftedEntryID == entry.id
                rowReorderLiftTracker.liftedEntryID = nil
                guard wasLifted,
                      viewModel.entries.count >= 2,
                      let currentIndex = viewModel.entries.firstIndex(where: { $0.id == entry.id }) else { return }
                let dy = value.translation.height
                let stride = PasteQueueHUDMetrics.rowHeight + PasteQueueHUDMetrics.rowSpacing
                let minDY = -CGFloat(currentIndex) * stride
                let maxDY = CGFloat(viewModel.entries.count - 1 - currentIndex) * stride
                let clampedDY = min(max(dy, minDY), maxDY)
                let deltaSlots = Int((clampedDY / stride).rounded())
                let finalTarget = max(0, min(viewModel.entries.count - 1, currentIndex + deltaSlots))
                if finalTarget != currentIndex {
                    withAnimation(reduceMotion ? PasteQueueHUDMotion.reduceMotionCrossfade : PasteQueueHUDMotion.dragSwap) {
                        PasteQueueService.shared.reorderEntry(fromIndex: currentIndex, toIndex: finalTarget)
                    }
                }
            }
    }

    private var rowExitAnimation: Animation {
        if reduceMotion { return PasteQueueHUDMotion.reduceMotionCrossfade }
        return viewModel.isRapidFire ? PasteQueueHUDMotion.rowExitRapid : PasteQueueHUDMotion.rowExit
    }

    private var rowTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        let insertionOffset: CGFloat = (viewModel.order == .newestFirst || viewModel.lastArrivalIsUndo) ? -6 : 6
        let insertion = AnyTransition.opacity.combined(with: .offset(y: insertionOffset))
        let removal: AnyTransition = viewModel.lastRemovedViaDiscard
            ? .opacity.combined(with: .offset(x: 10))
            : .opacity.combined(with: .offset(y: -6)).combined(with: .scale(scale: 0.98))
        return .asymmetric(insertion: insertion, removal: removal)
    }

    // MARK: - Accessibility & Math Helpers

    private var hudAccessibilityTitle: String {
        viewModel.isCollectingCopies
            ? NSLocalizedString("粘贴栈", comment: "Paste Stack")
            : NSLocalizedString("队列模式", comment: "Queue mode")
    }

    private var hudAccessibilityValue: String {
        switch viewModel.displayState {
        case .emptyReady:
            return NSLocalizedString("按 ⌘C 复制", comment: "Copy with Cmd+C hint")
        case .completedDone:
            return NSLocalizedString("完成", comment: "Done")
        case .items(let count):
            return String.localizedStringWithFormat(
                NSLocalizedString("%lld 项", comment: "Stack item count"),
                Int64(count)
            )
        }
    }

    private func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }
}

extension View {
    func reportHUDInteractiveRect(in spaceName: String) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: PasteQueueHUDInteractiveRectsKey.self,
                    value: [proxy.frame(in: .named(spaceName))]
                )
            }
        )
    }
}
