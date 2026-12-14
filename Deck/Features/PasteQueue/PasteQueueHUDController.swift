// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Darwin
import SwiftUI

@MainActor
final class PasteQueueHUDController: NSObject {
    static let shared = PasteQueueHUDController()
    private(set) static weak var existing: PasteQueueHUDController?
    /// Tracks the active row peek tooltip owned by the HUD so `hide()` dismisses it synchronously.
    static var activeTooltipOwnerID: UUID?

    private static let windowReleaseDelay: TimeInterval = 5.0
    private(set) var window: NSWindow?
    private var hudPanel: DraggableHUDPanel?
    private var rootContainer: NSView?
    private var hostingView: NSHostingView<PasteQueueHUDView>?
    private var animator: PasteQueueHUDWindowAnimator?
    private var viewModel = PasteQueueHUDViewModel()
    private var windowReleaseWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?

    var isDismissing: Bool {
        animator?.isDismissing == true || window?.isVisible != true
    }

    #if DEBUG
    var debugPanelCursorModeDescription: String {
        hudPanel?.cursorMode.debugDescription ?? "none"
    }
    var debugPanelIsDragging: Bool {
        hudPanel?.isDragging == true
    }
    #endif

    // VoiceOver & rapid-fire transition tracking
    private var previousEntryCount: Int = 0
    private var previousToast: PasteQueueFooterToast?
    private var previousArrivalID: UUID?
    private var previousOrder: PasteStackOrder = .oldestFirst
    private var wasCollectingCopiesForCompletion: Bool = false
    private var wasShowingHUD: Bool = false
    private var recentPopTimestamps: [CFTimeInterval] = []

    private override init() {
        super.init()
        Self.existing = self
    }

    /// Synchronizes live Paste All eligibility into the HUD view model whenever paste claims change.
    func syncPasteClaimEligibility() {
        guard window != nil else { return }
        let canPasteAll = PasteQueueService.shared.canPasteAllText
        if viewModel.canPasteAllText != canPasteAll {
            viewModel.canPasteAllText = canPasteAll
        }
    }

    func show() {
        windowReleaseWork?.cancel()
        windowReleaseWork = nil

        let service = PasteQueueService.shared
        guard service.shouldShowHUD else {
            hide(style: .immediate)
            return
        }

        let wasVisible = (window?.isVisible == true) && (animator?.isDismissing != true)
        syncViewModel(from: service, isFreshOpen: !wasVisible)

        if window == nil {
            createWindow()
        }

        configureWindowSharing()
        hudPanel?.displayState = viewModel.displayState

        if !wasVisible {
            let anchor = resolvedAnchorOrigin(for: viewModel.displayState)
            animator?.present(state: viewModel.displayState, anchor: anchor)
            if service.isCollectingCopies && service.entries.isEmpty {
                announceVoiceOver(
                    NSLocalizedString("粘贴栈已打开，按 Command C 复制内容。", comment: "VoiceOver: Paste Stack open"),
                    priority: .medium
                )
            }
        } else {
            animator?.resize(to: viewModel.displayState)
        }
        wasShowingHUD = true
    }

    func hide(style: PasteQueueHUDDismissalStyle = .earlyManual) {
        dismissActiveTooltip()
        hudPanel?.cancelDrag()

        if style == .immediate {
            viewModel.clearImmediately()
        } else if style == .completedDone {
            viewModel.entries.removeAll()
        }

        previousEntryCount = 0
        previousToast = nil
        previousArrivalID = nil
        wasShowingHUD = false
        recentPopTimestamps.removeAll()

        guard let animator else {
            window?.orderOut(nil)
            viewModel.clearImmediately()
            scheduleWindowTeardown()
            return
        }

        animator.dismiss(style: style) { [weak self] in
            guard let self else { return }
            self.viewModel.clearImmediately()
            self.hudPanel?.displayState = .emptyReady
            self.hudPanel?.interactiveRectsInTopDownSpace = []
            self.scheduleWindowTeardown()
        }
    }

    /// Shows the compact `"Done"` confirmation briefly before `PasteQueueService` calls `hide(style: .completedDone)`.
    func showCompletionAndHide() {
        windowReleaseWork?.cancel()
        windowReleaseWork = nil
        dismissActiveTooltip()

        let service = PasteQueueService.shared
        syncViewModel(from: service, isFreshOpen: false)

        if window == nil {
            createWindow()
        }
        configureWindowSharing()
        hudPanel?.displayState = .completedDone

        if window?.isVisible != true || animator?.isDismissing == true {
            let anchor = resolvedAnchorOrigin(for: .completedDone)
            animator?.present(state: .completedDone, anchor: anchor)
        } else {
            animator?.resize(to: .completedDone)
        }

        let completionAnnouncement = wasCollectingCopiesForCompletion
            ? NSLocalizedString("粘贴栈已完成。", comment: "VoiceOver: Paste Stack complete")
            : NSLocalizedString("队列已完成。", comment: "VoiceOver: Queue complete")
        announceVoiceOver(completionAnnouncement, priority: .high)
    }

    /// Syncs HUD state & triggers smooth upward/downward window resize when item count changes.
    func update() {
        let service = PasteQueueService.shared
        if !service.shouldShowHUD {
            hide(style: .earlyManual)
            return
        }

        let wasVisible = (window?.isVisible == true) && (animator?.isDismissing != true)
        if !wasVisible {
            show()
            return
        }

        syncViewModel(from: service, isFreshOpen: false)
        hudPanel?.displayState = viewModel.displayState
        animator?.resize(to: viewModel.displayState)
    }

    func configureWindowSharing() {
        let sharingType: NSWindow.SharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
        window?.sharingType = sharingType
        DeckPanelTooltipController.configureWindowSharingIfInitialized(sharingType)
        if !DeckUserDefaults.showDuringScreenShare {
            dismissActiveTooltip()
        }
    }

    func createWindow() {
        let initialSize = PasteQueueHUDMetrics.size(for: .emptyReady)
        let panel = DraggableHUDPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        panel.level = .popUpMenu
        panel.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true

        let root = NSView(frame: NSRect(origin: .zero, size: initialSize))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor
        root.autoresizingMask = [.width, .height]

        let hudView = PasteQueueHUDView(
            viewModel: viewModel,
            onInteractiveRectsChanged: { [weak panel] rects in
                panel?.interactiveRectsInTopDownSpace = rects
            }
        )
        let hosting = NSHostingView(rootView: hudView)
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.frame = NSRect(origin: .zero, size: initialSize)
        hosting.autoresizingMask = [.width, .height]

        root.addSubview(hosting)
        panel.contentView = root
        panel.installPointerTracking()

        let windowAnimator = PasteQueueHUDWindowAnimator(window: panel) { [weak self] scale in
            self?.viewModel.scaleState.scale = scale
        }
        panel.onDragStart = { [weak self, weak windowAnimator] in
            self?.dismissActiveTooltip()
            windowAnimator?.beginUserDrag()
        }
        panel.onDragMove = { [weak windowAnimator] origin in
            windowAnimator?.syncAfterDrag(origin: origin)
        }
        panel.onDragEnd = { [weak windowAnimator] origin in
            DeckUserDefaults.pasteQueueHUDPosition = origin
            windowAnimator?.endUserDrag(origin: origin)
        }
        panel.onDragCancel = { [weak panel, weak windowAnimator] in
            guard let origin = panel?.frame.origin else { return }
            windowAnimator?.endUserDrag(origin: origin)
        }
        panel.onHoverInteraction = {
            PasteQueueService.shared.noteHUDInteraction()
        }

        self.hudPanel = panel
        self.rootContainer = root
        self.hostingView = hosting
        self.animator = windowAnimator
        self.window = panel

        installScreenObserver()
    }

    // MARK: - ViewModel Synchronization & VoiceOver

    private func syncViewModel(from service: PasteQueueService, isFreshOpen: Bool) {
        let oldCount = previousEntryCount
        let newEntries = service.entries
        let newCount = newEntries.count
        let oldToast = previousToast
        let oldArrivalID = previousArrivalID
        let oldOrder = previousOrder

        if service.isQueueMode {
            wasCollectingCopiesForCompletion = service.isCollectingCopies
        }

        let isUndoArrival = service.lastArrivalWasUndo
            && service.lastArrivalEntryID != nil
            && service.lastArrivalEntryID != oldArrivalID

        // Detect rapid-fire paste cadence to tighten row exit curves (90ms vs 140ms).
        if newCount < oldCount && !service.lastRemovedViaDiscard {
            let now = CACurrentMediaTime()
            recentPopTimestamps = recentPopTimestamps.filter { now - $0 < 0.30 }
            recentPopTimestamps.append(now)
            viewModel.isRapidFire = recentPopTimestamps.count >= 2
        } else {
            viewModel.isRapidFire = false
        }

        // Set listPinAlignment synchronously BEFORE mutating `entries` so SwiftUI eliminates vertical boomerang.
        viewModel.listPinAlignment = service.lastListPinAlignment == .bottom ? .bottom : .top
        viewModel.lastRemovedViaDiscard = service.lastRemovedViaDiscard
        viewModel.isCollectingCopies = service.isCollectingCopies
        viewModel.order = service.order
        viewModel.forcePlainText = service.forcePlainText
        viewModel.canUndoLastPaste = service.canUndoLastPaste
        viewModel.canPasteAllText = service.canPasteAllText
        viewModel.footerToast = service.footerToast
        viewModel.isShowingDoneConfirmation = service.isShowingDoneConfirmation
        viewModel.lastArrivalEntryID = service.lastArrivalEntryID
        viewModel.lastArrivalIsUndo = isUndoArrival
        viewModel.coalescePulseEntryID = service.coalescePulseEntryID
        viewModel.coalescePulseEpoch = service.coalescePulseEpoch
        viewModel.entries = newEntries
        if isFreshOpen {
            viewModel.openEpoch &+= 1
        }

        postVoiceOverAnnouncementsIfNeeded(
            service: service,
            oldCount: oldCount,
            newCount: newCount,
            oldToast: oldToast,
            oldOrder: oldOrder,
            isUndoArrival: isUndoArrival
        )

        previousEntryCount = newCount
        previousToast = service.footerToast
        previousArrivalID = service.lastArrivalEntryID
        previousOrder = service.order
    }

    private func postVoiceOverAnnouncementsIfNeeded(
        service: PasteQueueService,
        oldCount: Int,
        newCount: Int,
        oldToast: PasteQueueFooterToast?,
        oldOrder: PasteStackOrder,
        isUndoArrival: Bool
    ) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }

        if let toast = service.footerToast, toast != oldToast {
            switch toast {
            case .skippedPrivate:
                announceVoiceOver(
                    NSLocalizedString("已跳过私密内容", comment: "Skipped private item toast"),
                    priority: .high
                )
            case .stackFull(let limit):
                announceVoiceOver(
                    String.localizedStringWithFormat(
                        NSLocalizedString("粘贴栈已满，最多 %lld 项。", comment: "VoiceOver: Paste Stack full"),
                        Int64(limit)
                    ),
                    priority: .high
                )
            case .idleReminder:
                break
            }
            return
        }

        if wasShowingHUD && service.order != oldOrder {
            let message = service.order == .newestFirst
                ? NSLocalizedString("粘贴顺序：倒序。", comment: "VoiceOver: Order newest first")
                : NSLocalizedString("粘贴顺序：顺序。", comment: "VoiceOver: Order oldest first")
            announceVoiceOver(message, priority: .medium)
        } else if isUndoArrival && newCount > oldCount {
            announceVoiceOver(
                NSLocalizedString("已撤销上次粘贴。", comment: "VoiceOver: Undid last paste"),
                priority: .medium
            )
        } else if service.isCollectingCopies && newCount > oldCount && !isUndoArrival && wasShowingHUD {
            let message = service.order == .newestFirst
                ? String.localizedStringWithFormat(
                    NSLocalizedString("已加入粘贴栈顶部，共 %lld 项。", comment: "VoiceOver: Added to top of Paste Stack"),
                    Int64(newCount)
                )
                : String.localizedStringWithFormat(
                    NSLocalizedString("已加入粘贴栈，第 %lld 项。", comment: "VoiceOver: Added to Paste Stack"),
                    Int64(newCount)
                )
            announceVoiceOver(message, priority: .medium)
        } else if newCount < oldCount && service.lastRemovedViaDiscard {
            announceVoiceOver(
                String.localizedStringWithFormat(
                    NSLocalizedString("已移除，剩余 %lld 项。", comment: "VoiceOver: Removed remaining"),
                    Int64(newCount)
                ),
                priority: .medium
            )
        } else if newCount < oldCount && !service.lastRemovedViaDiscard && newCount > 0 {
            announceVoiceOver(
                String.localizedStringWithFormat(
                    NSLocalizedString("已粘贴，剩余 %lld 项。", comment: "VoiceOver: Pasted remaining"),
                    Int64(newCount)
                ),
                priority: .medium
            )
        }
    }

    private func announceVoiceOver(_ message: String, priority: NSAccessibilityPriorityLevel) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: priority.rawValue
            ]
        )
    }

    // MARK: - Placement, Teardown & Helpers

    private func resolvedAnchorOrigin(for state: PasteQueueHUDDisplayState) -> CGPoint {
        if let saved = DeckUserDefaults.pasteQueueHUDPosition {
            return saved
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return .zero
        }
        return PasteQueueHUDPlacement.defaultOrigin(
            for: PasteQueueHUDMetrics.size(for: state),
            on: screen.visibleFrame
        )
    }

    private func scheduleWindowTeardown() {
        windowReleaseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.window, !window.isVisible else { return }
            self.animator?.cancelAll()
            self.hudPanel?.removePointerTracking()
            self.removeScreenObserver()
            window.contentView = nil
            window.close()
            self.animator = nil
            self.hostingView = nil
            self.rootContainer = nil
            self.hudPanel = nil
            self.window = nil
            malloc_zone_pressure_relief(nil, 0)
        }
        windowReleaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.windowReleaseDelay, execute: work)
    }

    private func installScreenObserver() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.animator?.resyncForScreenChange()
            }
        }
    }

    private func removeScreenObserver() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }

    private func dismissActiveTooltip() {
        if let id = Self.activeTooltipOwnerID {
            DeckPanelTooltipController.hideIfInitialized(ownerID: id)
            Self.activeTooltipOwnerID = nil
        }
    }
}

// MARK: - Draggable Non-Activating Glass HUD Panel

/// Non-activating glass `NSPanel` with per-zone hit-testing, `>= 4 pt` drag dead-zone,
/// and per-zone cursor discipline (`openHand`/`closedHand` on draggable chrome, `arrow` on controls/rows).
private final class DraggableHUDPanel: ClearGlassPanel {
    enum CursorMode: Equatable {
        case arrow
        case openHand
        case closedHand

        var debugDescription: String {
            switch self {
            case .arrow: return "arrow"
            case .openHand: return "openHand"
            case .closedHand: return "closedHand"
            }
        }
    }

    var onDragStart: (() -> Void)?
    var onDragMove: ((NSPoint) -> Void)?
    var onDragEnd: ((NSPoint) -> Void)?
    var onDragCancel: (() -> Void)?
    var onHoverInteraction: (() -> Void)?
    var displayState: PasteQueueHUDDisplayState = .emptyReady
    /// Interactive control rects in top-down SwiftUI root coordinates, converted lazily with live `frame.size.height`.
    var interactiveRectsInTopDownSpace: [CGRect] = []

    private var grip: NSPoint?
    private var downScreenPoint: CGPoint?
    private(set) var isDragging = false
    private var trackingArea: NSTrackingArea?
    private(set) var cursorMode: CursorMode = .arrow

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func installPointerTracking() {
        removePointerTracking()
        guard let contentView else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        contentView.addTrackingArea(area)
        trackingArea = area
    }

    func removePointerTracking() {
        if let trackingArea, let contentView {
            contentView.removeTrackingArea(trackingArea)
        }
        trackingArea = nil
        cancelDrag()
    }

    /// Cancels any active window drag and restores `.arrow` ONLY if the HUD had switched the cursor to a hand.
    func cancelDrag() {
        let wasDragging = isDragging
        grip = nil
        downScreenPoint = nil
        isDragging = false
        if wasDragging {
            onDragCancel?()
        }
        applyCursor(.arrow)
    }

    private func applyCursor(_ mode: CursorMode) {
        guard cursorMode != mode else { return }
        cursorMode = mode
        switch mode {
        case .arrow: NSCursor.arrow.set()
        case .openHand: NSCursor.openHand.set()
        case .closedHand: NSCursor.closedHand.set()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isVisible else { return }
        onHoverInteraction?()
        updateCursor(forWindowPoint: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard isVisible else { return }
        updateCursor(forWindowPoint: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if !isDragging {
            applyCursor(.arrow)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            let point = event.locationInWindow
            if isDraggablePoint(point) {
                grip = point
                downScreenPoint = screenPointerLocation(from: event)
                isDragging = false
            } else {
                grip = nil
                downScreenPoint = nil
                isDragging = false
            }
            super.sendEvent(event)

        case .leftMouseDragged:
            guard let grip,
                  let pointer = screenPointerLocation(from: event),
                  let top = NSScreen.screens.first?.frame.maxY else {
                super.sendEvent(event)
                return
            }

            if !isDragging {
                if let downScreenPoint {
                    let distance = hypot(pointer.x - downScreenPoint.x, pointer.y - downScreenPoint.y)
                    guard distance >= PasteQueueHUDMotion.windowDragDeadZone else {
                        super.sendEvent(event)
                        return
                    }
                }
                isDragging = true
                onDragStart?()
                applyCursor(.closedHand)
            }

            let clampedOrigin = PasteQueueHUDPlacement.origin(
                closestTo: NSPoint(x: pointer.x - grip.x, y: top - pointer.y - grip.y),
                size: frame.size,
                on: NSScreen.screens.map(\.visibleFrame)
            )
            setFrameOrigin(clampedOrigin)
            onDragMove?(clampedOrigin)

        case .leftMouseUp:
            let wasDragging = isDragging
            let releasedPoint = event.locationInWindow
            grip = nil
            downScreenPoint = nil
            isDragging = false

            if wasDragging {
                onDragEnd?(frame.origin)
                updateCursor(forWindowPoint: releasedPoint)
                // Swallow mouseUp after a window drag so releasing never triggers a stray button tap.
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }

    /// True ONLY for draggable chrome (Header/Footer non-button areas, outer 6pt margins, Ready/Done bands).
    /// Interactive buttons (`↓ Oldest`, `Aa`, `×`, `↩ Undo`, `Paste All`, `Close`) and list rows return `false`.
    private func isDraggablePoint(_ point: NSPoint) -> Bool {
        let size = frame.size
        guard point.x >= 0, point.x <= size.width, point.y >= 0, point.y <= size.height else {
            return false
        }

        let swiftUIPoint = CGPoint(x: point.x, y: size.height - point.y)
        if interactiveRectsInTopDownSpace.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(swiftUIPoint) }) {
            return false
        }

        switch displayState {
        case .completedDone:
            return true
        case .emptyReady:
            // Protect trailing Close button even before SwiftUI preference rects report on frame 0.
            return point.x < size.width - 36
        case .items:
            // Outer 6pt horizontal margins remain draggable.
            if point.x <= PasteQueueHUDMetrics.horizontalInset
                || point.x >= size.width - PasteQueueHUDMetrics.horizontalInset {
                return true
            }
            // Footer band [0, footerHeight] and Header band [H - headerHeight, H] are draggable outside interactive controls.
            if point.y <= PasteQueueHUDMetrics.footerHeight {
                return true
            }
            if point.y >= size.height - PasteQueueHUDMetrics.headerHeight {
                return true
            }
            // List rows zone: handles click-to-paste, hover ×, scroll, and vertical drag-to-reorder.
            return false
        }
    }

    private func updateCursor(forWindowPoint point: NSPoint) {
        if isDragging {
            applyCursor(.closedHand)
        } else if isDraggablePoint(point) {
            applyCursor(.openHand)
        } else {
            applyCursor(.arrow)
        }
    }

    private func screenPointerLocation(from event: NSEvent) -> CGPoint? {
        if let cgLocation = event.cgEvent?.location {
            return cgLocation
        }
        guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let screenPoint = convertPoint(toScreen: event.locationInWindow)
        return CGPoint(x: screenPoint.x, y: top - screenPoint.y)
    }
}
