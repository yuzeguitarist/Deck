// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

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

enum PasteQueueHUDRegion {
    case band
    case header
    case list
    case footer
}

// MARK: - Unified Paste Stack / Queue Mode HUD View

struct PasteQueueHUDView: View {
    static let rootSpace = "pasteQueueHUDRoot"
    static let headerSpace = "pasteQueueHUDHeader"
    static let footerSpace = "pasteQueueHUDFooter"
    static let readySpace = "pasteQueueHUDReady"
    private static let scrollSpace = "pasteQueueHUDScroll"

    @Bindable var viewModel: PasteQueueHUDViewModel
    let region: PasteQueueHUDRegion
    var onHeaderInteractiveRectsChanged: (([CGRect]) -> Void)?
    var onFooterInteractiveRectsChanged: (([CGRect]) -> Void)?
    var onReadyInteractiveRectsChanged: (([CGRect]) -> Void)?

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var hoveredEntryID: UUID?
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
    @State private var rowActions = PasteQueueHUDRowActions(
        onPaste: { PasteQueueService.shared.pasteEntry(id: $0) },
        onRemove: { _ in },
        onHoverChanged: { _, _ in }
    )

    var body: some View {
        #if DEBUG
        let _ = PasteQueueHUDMotion.debugBypassMemOptSnap ? PasteQueueHUDMotionTelemetry.shared.noteRootBodyEval() : ()
        #endif
        let chromeMode = viewModel.chromeMode

        Group {
            switch region {
            case .band:
                switch chromeMode {
                case .completedDone:
                    doneConfirmationBand
                case .emptyReady:
                    emptyReadyBand
                        .contextMenu {
                            hudContextMenuItems
                        }
                case .populated:
                    EmptyView()
                }
            case .header:
                if chromeMode == .populated {
                    headerBar
                        .contextMenu {
                            hudContextMenuItems
                        }
                }
            case .list:
                if chromeMode == .populated {
                    listViewport(activeShortcutText: viewModel.activeShortcutText)
                        .contextMenu {
                            hudContextMenuItems
                        }
                        .onAppear {
                            wireRowActions()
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
                }
            case .footer:
                if chromeMode == .populated {
                    footerBar(
                        queueShortcutText: viewModel.queueShortcutText,
                        isInterceptingCmdV: viewModel.isInterceptingCmdV
                    )
                    .contextMenu {
                        hudContextMenuItems
                    }
                }
            }
        }
        .frame(width: PasteQueueHUDMetrics.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: Self.rootSpace)
        .onChange(of: viewModel.openEpoch) { _, _ in
            resetTransientInteractionState()
        }
        .onChange(of: viewModel.isHUDHovered) { _, hovering in
            if !hovering {
                hoveredEntryID = nil
            }
        }
        .onDisappear {
            resetTransientInteractionState()
        }
    }

    private func wireRowActions() {
        rowActions.onPaste = { id in
            PasteQueueService.shared.pasteEntry(id: id)
        }
        rowActions.onRemove = { id in
            let animation = reduceMotion
                ? PasteQueueHUDMotion.reduceMotionCrossfade
                : (viewModel.isRapidFire ? PasteQueueHUDMotion.rowExitRapid : PasteQueueHUDMotion.rowExit)
            withAnimation(animation) {
                PasteQueueService.shared.removeEntry(id: id)
            }
        }
        rowActions.onHoverChanged = { id, hovering in
            if hovering {
                if hoveredEntryID != id {
                    hoveredEntryID = id
                }
            } else if hoveredEntryID == id {
                hoveredEntryID = nil
            }
        }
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
                idleCloseChip(zone: .ready)
            } else {
                if viewModel.footerToast == nil && viewModel.canUndoLastPaste {
                    readyUndoButton
                }
                closeHUDButton(zone: .ready)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 9)
        .frame(minHeight: PasteQueueHUDMetrics.emptyReadyHeight, maxHeight: .infinity, alignment: .center)
        .coordinateSpace(name: Self.readySpace)
        .onPreferenceChange(PasteQueueHUDReadyRectsKey.self) { rects in
            onReadyInteractiveRectsChanged?(rects)
        }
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
            if MemOptIsolation.isActive && !PasteQueueHUDMotion.debugBypassMemOptSnap { return }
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
            if MemOptIsolation.isActive && !PasteQueueHUDMotion.debugBypassMemOptSnap { return }
            #endif
            doneCheckScale = 0.78
            doneCheckOpacity = 0.0
            withAnimation(.spring(duration: 0.20, bounce: 0.0)) {
                doneCheckScale = 1.0
                doneCheckOpacity = 1.0
            }
        }
    }

    // MARK: - States B / C / D: Header, List Viewport & Footer Regions (102..294 pt)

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
                    .foregroundStyle(PasteStackColors.textSecondary)
                    .fixedSize()
            }

            Spacer(minLength: 4)

            HStack(spacing: Const.space4) {
                orderTogglePill
                plainTextTogglePill
                closeHUDButton(zone: .header)
            }
        }
        .padding(.top, 7)
        .padding(.bottom, 7)
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .frame(height: PasteQueueHUDMetrics.headerHeight)
        .coordinateSpace(name: Self.headerSpace)
        .onPreferenceChange(PasteQueueHUDHeaderRectsKey.self) { rects in
            onHeaderInteractiveRectsChanged?(rects)
        }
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
        .reportHUDInteractiveRect(in: .header)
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
        .reportHUDInteractiveRect(in: .header)
        .help(NSLocalizedString("纯文本模式", comment: "Plain text mode tooltip"))
        .accessibilityLabel(NSLocalizedString("以纯文本粘贴", comment: "Paste as plain text"))
        .accessibilityValue(isOn ? NSLocalizedString("已开启", comment: "Accessibility state On") : NSLocalizedString("已关闭", comment: "Accessibility state Off"))
    }

    private func closeHUDButton(zone: PasteQueueHUDInteractiveZone) -> some View {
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
        .reportHUDInteractiveRect(in: zone)
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }

    // MARK: - List Viewport (32..224 pt, Persistent ScrollView + Dynamic Pin Alignment + Conditional Overflow Mask)

    private func listViewport(activeShortcutText: String) -> some View {
        let count = viewModel.rowSnapshots.count
        let isScrollable = count > PasteQueueHUDMetrics.maxVisibleRows
        let unclampedContentHeight = CGFloat(count) * PasteQueueHUDMetrics.rowHeight
            + CGFloat(max(0, count - 1)) * PasteQueueHUDMetrics.rowSpacing
        let targetViewportHeight = max(1, PasteQueueHUDMetrics.listHeight(for: count))
        let sixRowsHeight = CGFloat(PasteQueueHUDMetrics.maxVisibleRows) * PasteQueueHUDMetrics.rowHeight
            + CGFloat(PasteQueueHUDMetrics.maxVisibleRows - 1) * PasteQueueHUDMetrics.rowSpacing
        let defaultBottomProgress: CGFloat = (isScrollable && unclampedContentHeight > targetViewportHeight + 2) ? 1.0 : 0.0
        let topProgress: CGFloat = isScrollable ? scrollEdgeFade.topProgress : 0.0
        let bottomProgress: CGFloat = isScrollable
            ? (hasReportedScrollMetrics ? scrollEdgeFade.bottomProgress : defaultBottomProgress)
            : 0.0
        let topStop = min(0.30, 14.0 / targetViewportHeight)
        let bottomStop = min(0.95, max(0.70, sixRowsHeight / targetViewportHeight))
        let midBottomStop = min(0.985, bottomStop + (1.0 - bottomStop) * 0.62)

        return ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView(.vertical, showsIndicators: false) {
                    rowsStack(activeShortcutText: activeShortcutText)
                        .background {
                            if isScrollable {
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: PasteQueueScrollMetricsKey.self,
                                        value: PasteQueueScrollMetrics(
                                            minY: geo.frame(in: .named(Self.scrollSpace)).minY,
                                            contentHeight: geo.size.height
                                        )
                                    )
                                }
                            }
                        }
                }
                .scrollDisabled(!isScrollable)
                .frame(height: isScrollable ? nil : unclampedContentHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .coordinateSpace(name: Self.scrollSpace)
                .onPreferenceChange(PasteQueueScrollMetricsKey.self) { metrics in
                    let liveCount = viewModel.rowSnapshots.count
                    let liveScrollable = liveCount > PasteQueueHUDMetrics.maxVisibleRows
                    guard liveScrollable else { return }
                    let liveUnclampedHeight = CGFloat(liveCount) * PasteQueueHUDMetrics.rowHeight
                        + CGFloat(max(0, liveCount - 1)) * PasteQueueHUDMetrics.rowSpacing
                    let liveTargetViewport = max(1, PasteQueueHUDMetrics.listHeight(for: liveCount))
                    let measuredContentHeight = metrics.contentHeight > 0 ? metrics.contentHeight : liveUnclampedHeight
                    let scrollOffset = max(0, -metrics.minY)
                    let maxOffset = max(0, measuredContentHeight - liveTargetViewport)
                    let rawTop: CGFloat = smoothstep((scrollOffset - 2) / 12)
                    let rawBottom: CGFloat = maxOffset > 2 ? smoothstep((maxOffset - scrollOffset) / 12) : 0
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
                .modifier(
                    ConditionalScrollEdgeMask(
                        isEnabled: isScrollable && (topProgress > 0.001 || bottomProgress > 0.001),
                        topProgress: topProgress,
                        bottomProgress: bottomProgress,
                        topStop: topStop,
                        bottomStop: bottomStop,
                        midBottomStop: midBottomStop
                    )
                )
                .onChange(of: viewModel.order) { _, _ in
                    guard let firstID = viewModel.rowSnapshots.first?.id else { return }
                    withAnimation(reduceMotion ? nil : PasteQueueHUDMotion.orderReverse) {
                        proxy.scrollTo(firstID, anchor: .top)
                    }
                }
                .onChange(of: viewModel.lastArrivalEntryID) { _, newID in
                    guard let newID,
                          viewModel.rowSnapshots.count > PasteQueueHUDMetrics.maxVisibleRows,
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
                      viewModel.rowSnapshots.count > PasteQueueHUDMetrics.maxVisibleRows,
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
                if MemOptIsolation.isActive && !PasteQueueHUDMotion.debugBypassMemOptSnap { return }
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }

    private func rowsStack(activeShortcutText: String) -> some View {
        let snapshots = viewModel.rowSnapshots
        let count = snapshots.count
        let activeDragID = rowDrag.entryID
        let dragInsertionIndex = rowDrag.insertionIndex
        let dragSourceIndex = draggingSourceIndex
        return VStack(spacing: PasteQueueHUDMetrics.rowSpacing) {
            ForEach(snapshots) { snapshot in
                let index = snapshot.position - 1
                let entry = snapshot.entry
                let isDraggingThisRow = activeDragID == entry.id
                let showInsertionAbove = dragInsertionIndex == index && activeDragID != nil && !isDraggingThisRow && (dragSourceIndex ?? index) > index
                let showInsertionBelow = dragInsertionIndex == index && activeDragID != nil && !isDraggingThisRow && (dragSourceIndex ?? index) < index

                PasteQueueHUDRowView(
                    snapshot: snapshot,
                    position: snapshot.position,
                    totalCount: count,
                    isNext: index == 0,
                    isCollectingCopies: viewModel.isCollectingCopies,
                    activeShortcutText: index == 0 ? activeShortcutText : "",
                    isHovered: hoveredEntryID == entry.id && activeDragID == nil,
                    isDragging: isDraggingThisRow,
                    arrivalToken: viewModel.lastArrivalEntryID == entry.id ? entry.id : nil,
                    arrivalIsUndo: viewModel.lastArrivalIsUndo,
                    coalesceEpoch: viewModel.coalescePulseEntryID == entry.id ? viewModel.coalescePulseEpoch : 0,
                    actions: rowActions
                )
                .equatable()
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
            value: viewModel.entryIDs
        )
    }

    private var draggingSourceIndex: Int? {
        guard let draggingEntryID = rowDrag.entryID else { return nil }
        return viewModel.entries.firstIndex { $0.id == draggingEntryID }
    }

    private func resetTransientInteractionState() {
        hoveredEntryID = nil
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

private struct ConditionalScrollEdgeMask: ViewModifier {
    let isEnabled: Bool
    let topProgress: CGFloat
    let bottomProgress: CGFloat
    let topStop: CGFloat
    let bottomStop: CGFloat
    let midBottomStop: CGFloat

    func body(content: Content) -> some View {
        if isEnabled {
            content.mask {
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
        } else {
            content
        }
    }
}

extension View {
    @ViewBuilder
    func reportHUDInteractiveRect(in zone: PasteQueueHUDInteractiveZone) -> some View {
        switch zone {
        case .header:
            background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: PasteQueueHUDHeaderRectsKey.self,
                        value: [proxy.frame(in: .named(zone.coordinateSpaceName))]
                    )
                }
            )
        case .footer:
            background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: PasteQueueHUDFooterRectsKey.self,
                        value: [proxy.frame(in: .named(zone.coordinateSpaceName))]
                    )
                }
            )
        case .ready:
            background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: PasteQueueHUDReadyRectsKey.self,
                        value: [proxy.frame(in: .named(zone.coordinateSpaceName))]
                    )
                }
            )
        }
    }
}
