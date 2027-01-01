// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Darwin
import SwiftUI

@MainActor
final class PasteQueueHUDController: NSObject {
    static let shared = PasteQueueHUDController()
    private(set) static weak var existing: PasteQueueHUDController?

    private static let windowReleaseDelay: TimeInterval = 5.0
    private(set) var window: NSWindow?
    private var hudPanel: DraggableHUDPanel?
    private var rootContainer: NSView?
    private var surfaceView: PasteQueueHUDSurfaceView?
    private var bandHostingView: NSHostingView<PasteQueueHUDView>?
    private var headerHostingView: NSHostingView<PasteQueueHUDView>?
    private var listHostingView: NSHostingView<PasteQueueHUDView>?
    private var footerHostingView: NSHostingView<PasteQueueHUDView>?
    private var animator: PasteQueueHUDWindowAnimator?
    private var viewModel = PasteQueueHUDViewModel()
    private var rowPreviewCache: [UUID: (primaryText: String, fileIcon: NSImage?)] = [:]
    private var windowReleaseWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?

    private(set) lazy var preview = PasteStackPreview { [weak self] in
        guard let self, let panel = hudPanel, panel.isVisible, animator?.isDismissing != true else { return nil }
        return (panel, panel.capsuleFrame)
    }

    /// What is seen of the window, on the screen.
    var capsuleFrame: CGRect {
        hudPanel?.capsuleFrame ?? .zero
    }

    /// The pointer is on a row, at a point of the list.
    func pointerMoved(to point: CGPoint, overRow row: UUID) {
        guard let listHostingView, let window else { return }
        preview.pointerMoved(to: window.convertPoint(toScreen: listHostingView.convert(point, to: nil)), overRow: row)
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

    /// Synchronizes live Paste All eligibility and active shortcut display into the HUD view model
    /// whenever paste claims or shortcut preferences change, without observing `PasteQueueService` in SwiftUI `body`.
    func syncPasteClaimEligibility() {
        guard window != nil else { return }
        let service = PasteQueueService.shared
        let canPasteAll = service.canPasteAllText
        if viewModel.canPasteAllText != canPasteAll {
            viewModel.canPasteAllText = canPasteAll
        }
        syncShortcutDisplay(from: service)
    }

    func syncShortcutDisplay(from service: PasteQueueService = PasteQueueService.shared) {
        guard window != nil else { return }
        let activeShortcut = service.activePasteShortcutDisplayString
        if viewModel.activeShortcutText != activeShortcut {
            viewModel.activeShortcutText = activeShortcut
        }
        let queueShortcut = service.cachedQueuePasteShortcut.displayString
        if viewModel.queueShortcutText != queueShortcut {
            viewModel.queueShortcutText = queueShortcut
        }
        let intercepting = service.isPasteStackInterceptingCommandV
        if viewModel.isInterceptingCmdV != intercepting {
            viewModel.isInterceptingCmdV = intercepting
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
        syncSurfaceContentMode()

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
        preview.entries = []
        hudPanel?.cancelDrag()

        if style == .immediate {
            rowPreviewCache.removeAll()
            viewModel.clearImmediately()
        } else if style == .completedDone {
            rowPreviewCache.removeAll()
            viewModel.entries.removeAll()
            viewModel.rowSnapshots.removeAll()
            viewModel.entryIDs.removeAll()
        }

        previousEntryCount = 0
        previousToast = nil
        previousArrivalID = nil
        wasShowingHUD = false
        recentPopTimestamps.removeAll()

        guard let animator else {
            window?.orderOut(nil)
            rowPreviewCache.removeAll()
            viewModel.clearImmediately()
            scheduleWindowTeardown()
            return
        }

        animator.dismiss(style: style) { [weak self] in
            guard let self else { return }
            self.rowPreviewCache.removeAll()
            self.viewModel.clearImmediately()
            self.hudPanel?.displayState = .emptyReady
            self.hudPanel?.headerInteractiveRects = []
            self.hudPanel?.footerInteractiveRects = []
            self.hudPanel?.readyInteractiveRects = []
            self.syncSurfaceContentMode()
            self.scheduleWindowTeardown()
        }
    }

    /// Shows the compact `"Done"` confirmation briefly before `PasteQueueService` calls `hide(style: .completedDone)`.
    func showCompletionAndHide() {
        windowReleaseWork?.cancel()
        windowReleaseWork = nil

        let service = PasteQueueService.shared
        syncViewModel(from: service, isFreshOpen: false)

        if window == nil {
            createWindow()
        }
        configureWindowSharing()
        hudPanel?.displayState = .completedDone
        syncSurfaceContentMode()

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
        syncSurfaceContentMode()
        animator?.resize(to: viewModel.displayState)
    }

    func configureWindowSharing() {
        let sharingType: NSWindow.SharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
        window?.sharingType = sharingType
        preview.configureWindowSharing()
    }

    func createWindow() {
        let inset = PasteQueueHUDMetrics.shadowInset
        let initialCapsule = NSRect(origin: CGPoint(x: inset, y: inset), size: PasteQueueHUDMetrics.size(for: .emptyReady))
        let initialBounds = initialCapsule.insetBy(dx: -inset, dy: -inset)
        let panel = DraggableHUDPanel(
            contentRect: initialBounds,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        panel.level = .popUpMenu
        panel.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The glass has a shadow. The system's own would get square corners and a dark line from it.
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        // `ignoresMouseEvents` stays untouched: once it is set, clicks no longer go through the room for the shadow.
        panel.acceptsMouseMovedEvents = true

        let root = NSView(frame: initialBounds)
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor
        root.autoresizingMask = [.width, .height]

        func makeRegionHostingView(
            region: PasteQueueHUDRegion,
            initialHeight: CGFloat
        ) -> NSHostingView<PasteQueueHUDView> {
            let hudView = PasteQueueHUDView(
                viewModel: viewModel,
                region: region,
                onHeaderInteractiveRectsChanged: region == .header ? { [weak panel] rects in
                    panel?.headerInteractiveRects = rects
                } : nil,
                onFooterInteractiveRectsChanged: region == .footer ? { [weak panel] rects in
                    panel?.footerInteractiveRects = rects
                } : nil,
                onReadyInteractiveRectsChanged: region == .band ? { [weak panel] rects in
                    panel?.readyInteractiveRects = rects
                } : nil
            )
            let hosting = NSHostingView(rootView: hudView)
            hosting.sizingOptions = []
            hosting.safeAreaRegions = []
            hosting.frame = NSRect(x: 0, y: 0, width: PasteQueueHUDMetrics.width, height: initialHeight)
            hosting.autoresizingMask = []
            return hosting
        }

        let bandHosting = makeRegionHostingView(region: .band, initialHeight: PasteQueueHUDMetrics.emptyReadyHeight)
        let headerHosting = makeRegionHostingView(region: .header, initialHeight: PasteQueueHUDMetrics.headerHeight)
        let listHosting = makeRegionHostingView(region: .list, initialHeight: PasteQueueHUDMetrics.maxListHeight)
        let footerHosting = makeRegionHostingView(region: .footer, initialHeight: PasteQueueHUDMetrics.footerHeight)

        let surface = PasteQueueHUDSurfaceView(
            bandView: bandHosting,
            headerView: headerHosting,
            listView: listHosting,
            footerView: footerHosting
        )
        surface.frame = initialCapsule
        root.addSubview(surface)
        panel.surfaceView = surface
        panel.contentView = root
        panel.installPointerTracking()

        let windowAnimator = PasteQueueHUDWindowAnimator(window: panel, surfaceView: surface)
        panel.onDragStart = { [weak self, weak windowAnimator] in
            self?.preview.close()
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
            guard let origin = panel?.capsuleFrame.origin else { return }
            windowAnimator?.endUserDrag(origin: origin)
        }
        panel.isDismissingProvider = { [weak windowAnimator] in
            windowAnimator?.isDismissing == true
        }
        panel.onHoverChanged = { [weak self] hovering in
            guard let self else { return }
            if self.viewModel.isHUDHovered != hovering {
                self.viewModel.isHUDHovered = hovering
            }
            if hovering {
                PasteQueueService.shared.noteHUDInteraction()
            }
        }

        self.hudPanel = panel
        self.rootContainer = root
        self.surfaceView = surface
        self.bandHostingView = bandHosting
        self.headerHostingView = headerHosting
        self.listHostingView = listHosting
        self.footerHostingView = footerHosting
        self.animator = windowAnimator
        self.window = panel

        syncSurfaceContentMode()
        installScreenObserver()
    }

    private func syncSurfaceContentMode() {
        let state = viewModel.displayState
        let nextChromeMode: PasteQueueHUDChromeMode = switch state {
        case .emptyReady: .emptyReady
        case .items: .populated
        case .completedDone: .completedDone
        }
        if viewModel.chromeMode != nextChromeMode {
            viewModel.chromeMode = nextChromeMode
        }
        let pin: PasteQueueListPinAlignment = (viewModel.listPinAlignment == .bottom) ? .bottom : .top
        surfaceView?.configureContentMode(
            state: state,
            isCollectingCopies: viewModel.isCollectingCopies,
            listPinAlignment: pin
        )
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
        let nextRapidFire: Bool
        if newCount < oldCount && !service.lastRemovedViaDiscard {
            let now = CACurrentMediaTime()
            recentPopTimestamps = recentPopTimestamps.filter { now - $0 < 0.30 }
            recentPopTimestamps.append(now)
            nextRapidFire = recentPopTimestamps.count >= 2
        } else {
            nextRapidFire = false
        }
        if viewModel.isRapidFire != nextRapidFire {
            viewModel.isRapidFire = nextRapidFire
        }

        // Set listPinAlignment synchronously BEFORE mutating `entries` so SwiftUI eliminates vertical boomerang.
        let nextPinAlignment: Alignment = service.lastListPinAlignment == .bottom ? .bottom : .top
        if viewModel.listPinAlignment != nextPinAlignment {
            viewModel.listPinAlignment = nextPinAlignment
        }
        if viewModel.lastRemovedViaDiscard != service.lastRemovedViaDiscard {
            viewModel.lastRemovedViaDiscard = service.lastRemovedViaDiscard
        }
        if viewModel.isCollectingCopies != service.isCollectingCopies {
            viewModel.isCollectingCopies = service.isCollectingCopies
        }
        if viewModel.order != service.order {
            viewModel.order = service.order
        }
        if viewModel.forcePlainText != service.forcePlainText {
            viewModel.forcePlainText = service.forcePlainText
        }
        if viewModel.canUndoLastPaste != service.canUndoLastPaste {
            viewModel.canUndoLastPaste = service.canUndoLastPaste
        }
        if viewModel.canPasteAllText != service.canPasteAllText {
            viewModel.canPasteAllText = service.canPasteAllText
        }
        if viewModel.footerToast != service.footerToast {
            viewModel.footerToast = service.footerToast
        }
        if viewModel.isShowingDoneConfirmation != service.isShowingDoneConfirmation {
            viewModel.isShowingDoneConfirmation = service.isShowingDoneConfirmation
        }
        if viewModel.lastArrivalEntryID != service.lastArrivalEntryID {
            viewModel.lastArrivalEntryID = service.lastArrivalEntryID
        }
        if viewModel.lastArrivalIsUndo != isUndoArrival {
            viewModel.lastArrivalIsUndo = isUndoArrival
        }
        if viewModel.coalescePulseEntryID != service.coalescePulseEntryID {
            viewModel.coalescePulseEntryID = service.coalescePulseEntryID
        }
        if viewModel.coalescePulseEpoch != service.coalescePulseEpoch {
            viewModel.coalescePulseEpoch = service.coalescePulseEpoch
        }

        let activeShortcut = service.activePasteShortcutDisplayString
        if viewModel.activeShortcutText != activeShortcut {
            viewModel.activeShortcutText = activeShortcut
        }
        let queueShortcut = service.cachedQueuePasteShortcut.displayString
        if viewModel.queueShortcutText != queueShortcut {
            viewModel.queueShortcutText = queueShortcut
        }
        let intercepting = service.isPasteStackInterceptingCommandV
        if viewModel.isInterceptingCmdV != intercepting {
            viewModel.isInterceptingCmdV = intercepting
        }

        let newIDs = newEntries.map(\.id)
        if viewModel.entryIDs != newIDs {
            var nextCache: [UUID: (primaryText: String, fileIcon: NSImage?)] = Dictionary(minimumCapacity: newEntries.count)
            var nextSnapshots: [PasteQueueHUDRowSnapshot] = []
            nextSnapshots.reserveCapacity(newEntries.count)
            for (index, entry) in newEntries.enumerated() {
                let preview: (primaryText: String, fileIcon: NSImage?)
                if let cached = rowPreviewCache[entry.id] {
                    preview = cached
                } else {
                    preview = (
                        primaryText: PasteQueueHUDPreview.primaryText(for: entry.payload, imageDimensions: nil),
                        fileIcon: entry.payload.itemType == .file ? PasteQueueHUDPreview.fileIcon(for: entry.payload) : nil
                    )
                }
                nextCache[entry.id] = preview
                nextSnapshots.append(
                    PasteQueueHUDRowSnapshot(
                        entry: entry,
                        position: index + 1,
                        primaryText: preview.primaryText,
                        fileIcon: preview.fileIcon
                    )
                )
            }
            rowPreviewCache = nextCache
            viewModel.entries = newEntries
            preview.entries = newEntries
            viewModel.rowSnapshots = nextSnapshots
            viewModel.entryIDs = newIDs
        }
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
            self.preview.releaseWindow()
            window.contentView = nil
            window.close()
            self.animator = nil
            self.bandHostingView = nil
            self.headerHostingView = nil
            self.listHostingView = nil
            self.footerHostingView = nil
            self.surfaceView = nil
            self.rootContainer = nil
            self.hudPanel = nil
            self.window = nil
            self.rowPreviewCache.removeAll()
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
                self?.preview.close()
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
    var isDismissingProvider: (() -> Bool)?
    var onHoverChanged: ((Bool) -> Void)?
    var displayState: PasteQueueHUDDisplayState = .emptyReady
    weak var surfaceView: PasteQueueHUDSurfaceView?
    /// Interactive control rects in zone-local top-down coordinates (constant across height resizes).
    var headerInteractiveRects: [CGRect] = []
    var footerInteractiveRects: [CGRect] = []
    var readyInteractiveRects: [CGRect] = []

    private var grip: NSPoint?
    private var downScreenPoint: CGPoint?
    private(set) var isDragging = false
    private var trackingArea: NSTrackingArea?
    private var touchDrag: TouchDrag?
    private(set) var cursorMode: CursorMode = .arrow

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The room for the shadow may lie outside of the screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// What is seen of the window, on the screen.
    var capsuleFrame: CGRect {
        guard let surfaceView else { return frame }
        return surfaceView.frame.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    private func moveCapsule(to origin: CGPoint) {
        let inWindow = surfaceView?.frame.origin ?? .zero
        setFrameOrigin(CGPoint(x: origin.x - inWindow.x, y: origin.y - inWindow.y))
    }

    func installPointerTracking() {
        removePointerTracking()
        // Of the capsule only: the room for its shadow is not part of it.
        guard let surfaceView else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        surfaceView.addTrackingArea(area)
        trackingArea = area
        touchDrag = TouchDrag(on: surfaceView, from: { [weak self] in self?.isDraggablePoint($0) ?? false }) { [weak self] in self?.follow($0) }
    }

    func removePointerTracking() {
        if let trackingArea, let surfaceView {
            surfaceView.removeTrackingArea(trackingArea)
        }
        trackingArea = nil
        touchDrag = nil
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
        onHoverChanged?(true)
        updateCursor(forWindowPoint: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard isVisible else { return }
        updateCursor(forWindowPoint: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(false)
        if !isDragging {
            applyCursor(.arrow)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            let point = event.locationInWindow
            if isDraggablePoint(point) {
                grip = surfacePoint(point)
                downScreenPoint = screenPointerLocation(from: event)
                isDragging = false
            } else {
                grip = nil
                downScreenPoint = nil
                isDragging = false
            }
            super.sendEvent(event)

        case .leftMouseDragged:
            guard grip != nil, let pointer = screenPointerLocation(from: event) else {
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
            drag(to: pointer)

        case .leftMouseUp:
            let wasDragging = isDragging
            let releasedPoint = event.locationInWindow
            grip = nil
            downScreenPoint = nil
            isDragging = false

            if wasDragging {
                onDragEnd?(capsuleFrame.origin)
                updateCursor(forWindowPoint: releasedPoint)
                // Swallow mouseUp after a window drag so releasing never triggers a stray button tap.
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }

    private func surfacePoint(_ point: NSPoint) -> NSPoint {
        surfaceView.map { $0.convert(point, from: nil) } ?? point
    }

    private func drag(to pointer: CGPoint) {
        guard let grip, let top = NSScreen.screens.first?.frame.maxY else { return }
        let clampedOrigin = PasteQueueHUDPlacement.origin(
            closestTo: NSPoint(x: pointer.x - grip.x, y: top - pointer.y - grip.y),
            size: capsuleFrame.size,
            on: NSScreen.screens.map(\.visibleFrame)
        )
        moveCapsule(to: clampedOrigin)
        onDragMove?(clampedOrigin)
    }

    private func follow(_ phase: TouchDrag.Phase) {
        switch phase {
        case .began:
            guard let start = touchDrag?.start else { return }
            grip = surfacePoint(start)
            downScreenPoint = screenLocation(of: start)
            isDragging = true
            onDragStart?()
        case .moved(let distance):
            guard let downScreenPoint else { return }
            drag(to: CGPoint(x: downScreenPoint.x + distance.width, y: downScreenPoint.y - distance.height))
        case .ended:
            guard isDragging else { return }
            grip = nil
            downScreenPoint = nil
            isDragging = false
            onDragEnd?(capsuleFrame.origin)
        case .cancelled:
            cancelDrag()
        }
    }

    /// True ONLY for draggable chrome (Header/Footer non-button areas, outer 6pt margins, Ready/Done bands).
    /// Interactive buttons (`↓ Oldest`, `Aa`, `×`, `↩ Undo`, `Paste All`, `Close`) and list rows return `false`.
    private func isDraggablePoint(_ point: NSPoint) -> Bool {
        if isDismissingProvider?() == true {
            return false
        }
        let localPoint: NSPoint
        let size: CGSize
        if let surfaceView {
            localPoint = surfaceView.convert(point, from: nil)
            size = surfaceView.bounds.size
        } else {
            localPoint = point
            size = frame.size
        }

        guard localPoint.x >= 0, localPoint.x <= size.width, localPoint.y >= 0, localPoint.y <= size.height else {
            return false
        }

        switch displayState {
        case .completedDone:
            return true
        case .emptyReady:
            let readyPoint = CGPoint(x: localPoint.x, y: size.height - localPoint.y)
            if readyInteractiveRects.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(readyPoint) }) {
                return false
            }
            // Protect trailing Close button even before SwiftUI preference rects report on frame 0.
            return localPoint.x < size.width - 36
        case .items:
            // Header band [H - headerHeight, H]
            if localPoint.y >= size.height - PasteQueueHUDMetrics.headerHeight {
                let headerPoint = CGPoint(x: localPoint.x, y: size.height - localPoint.y)
                if headerInteractiveRects.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(headerPoint) }) {
                    return false
                }
                return true
            }
            // Footer band [0, footerHeight]
            if localPoint.y <= PasteQueueHUDMetrics.footerHeight {
                let footerPoint = CGPoint(x: localPoint.x, y: PasteQueueHUDMetrics.footerHeight - localPoint.y)
                if footerInteractiveRects.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(footerPoint) }) {
                    return false
                }
                return true
            }
            // Outer 6pt horizontal margins remain draggable.
            if localPoint.x <= PasteQueueHUDMetrics.horizontalInset
                || localPoint.x >= size.width - PasteQueueHUDMetrics.horizontalInset {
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
        return screenLocation(of: event.locationInWindow)
    }

    private func screenLocation(of point: NSPoint) -> CGPoint? {
        guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let screenPoint = convertPoint(toScreen: point)
        return CGPoint(x: screenPoint.x, y: top - screenPoint.y)
    }
}
