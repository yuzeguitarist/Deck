// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

@Observable
final class MainWindowController: NSWindowController, @unchecked Sendable {
    static let shared = MainWindowController()
    private(set) static weak var existing: MainWindowController?

    #if DEBUG
    /// For checks: the panel stays behind the desktop picture and leaves the keyboard and the pointer alone.
    @ObservationIgnored static var isStaged = false
    #endif

    private var windowHeight: CGFloat { DeckViewModel.shared.horizontalPanelHeight }
    private let panelScreenEdgeGutter: CGFloat = Const.verticalWindowInset
    private(set) var preApp: NSRunningApplication?
    private var pendingPreApp: NSRunningApplication?
    private var reopenedFrom: NSRunningApplication?
    
    let viewController = MainViewController()
    let vm = DeckViewModel.shared
    private let dataStore = DeckDataStore.shared
    @ObservationIgnored var adaptiveBackdropDark: Bool?
    /// The window that the panel was opened over.
    @ObservationIgnored var adaptiveBackdropWindow: CGWindowID?
    /// The place whose look was noted last since the panel opened, so each counts once.
    @ObservationIgnored var notedBackdropPlace: String?
    @ObservationIgnored var isAdaptiveAppearanceSessionActive = false
    @ObservationIgnored weak var adaptiveAppearanceTargetScreen: NSScreen?
    
    // Prevent window from closing during/after authentication
    private var isAuthenticating = false
    private var justAuthenticated = false
    
    // Block panel opening during encryption/decryption
    private var isProcessingData = false
    
    private enum PendingPresentation {
        case toggle
        case set(Bool)
    }

    private var isAnimating = false
    private var pendingPresentation: PendingPresentation?
    private var restoreFocusAfterDismiss = false
    private var restoreFocusForPaste = false
    private var pendingDismissRestoreCompletions: [() -> Void] = []

    // Defer heavier cleanup until the panel stays closed for a short moment.
    private var deferredCleanupTask: Task<Void, Never>?

    private var lastFocusArea: FocusArea?
    private var lastVimInsertMode: Bool?
    var overlayGuard = PasteDeliveryGuardCore.OverlayGuard()

    // Ignore transient focus churn right after showing the panel.
    private var ignoreResignUntil: CFTimeInterval = 0
    private let resignIgnoreIntervalAfterPresent: CFTimeInterval = 0.35

    private var globalMouseMonitor: Any?
    private var dragEndGlobalMonitor: Any?
    private var dragEndLocalMonitor: Any?
    private var previousPresentationOptions: NSApplication.PresentationOptions?
    private var dockWorkItem: DispatchWorkItem?
    private let dockHideDelay: TimeInterval = -1
    private let dockShowDelay: TimeInterval = 0.10
    private var isClipItemDragLevelRelaxed = false
    private var pinnedObservers: [NSObjectProtocol] = []

    // MARK: - Panel Resize (horizontal mode top-edge drag)
    private var isResizing = false
    private var isHoveringResizeZone = false
    private var resizeDragStartY: CGFloat = 0
    private var resizeDragStartHeight: CGFloat = 0
    private var localResizeMouseMonitor: Any?
    
    private init() {
        let panel = DeckPanel(contentViewController: viewController)
        super.init(window: panel)
        Self.existing = self
        setupWindow()
        layoutPanel()
    }
    
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }
    
    private func setupWindow() {
        guard let win = window as? NSPanel else { return }
        
        win.styleMask = [.borderless]
        win.isOpaque = false
        win.backgroundColor = .clear
        updateShadowForCurrentAppearance(on: win)
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovable = false
        win.isMovableByWindowBackground = false
        win.hidesOnDeactivate = false
        win.isReleasedWhenClosed = false
        updateCollectionBehavior()
        win.ignoresMouseEvents = true
        win.delegate = self
        applyWindowLevelPreference()
        
        configureWindowSharing()
    }

    func applyWindowLevelPreference() {
        guard let win = window else { return }
        win.level = resolvedWindowLevel()
    }

    private func resolvedWindowLevel() -> NSWindow.Level {
        #if DEBUG
        if Self.isStaged || MemOptIsolation.isActive { return NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1) }
        #endif
        guard DeckUserDefaults.keepPanelAboveOtherApps else { return vm.isPanelPinned ? .floating : .normal }
        // A panel that stays open leaves the menus and drags of other apps above it.
        if vm.isPanelPinned { return .statusBar }
        return isClipItemDragLevelRelaxed ? .statusBar : .screenSaver
    }

    func beginClipItemDragWindowLevelRelaxation() {
        guard DeckUserDefaults.keepPanelAboveOtherApps else { return }

        if !isClipItemDragLevelRelaxed {
            isClipItemDragLevelRelaxed = true
            applyWindowLevelPreference()
            if PreviewWindowController.isInitialized {
                PreviewWindowController.shared.beginClipItemDragWindowLevelRelaxation()
            }
        }

        startClipItemDragEndMonitoring()
    }

    func endClipItemDragWindowLevelRelaxation() {
        stopClipItemDragEndMonitoring()

        guard isClipItemDragLevelRelaxed else { return }
        isClipItemDragLevelRelaxed = false
        applyWindowLevelPreference()
        if PreviewWindowController.isInitialized {
            PreviewWindowController.shared.endClipItemDragWindowLevelRelaxation()
        }
    }
    
    func configureWindowSharing() {
        guard let win = window else { return }
        
        if DeckUserDefaults.showDuringScreenShare {
            win.sharingType = .readOnly
        } else {
            win.sharingType = .none
        }
    }
    
    func layoutPanel(screen: NSScreen? = nil) {
        if vm.layoutMode == .vertical {
            layoutToSide(screen: screen)
        } else {
            layoutToBottom(screen: screen)
        }
    }

    func layoutToBottom(screen: NSScreen? = nil) {
        let targetScreen = screen ?? activeScreen()
        guard let screen = targetScreen else { return }
        let frame = screen.frame
        let horizontalInset = panelScreenEdgeGutter
        let verticalOffset = panelScreenEdgeGutter
        let adjustedWidth = max(frame.width - horizontalInset * 2, 1)
        viewController.updatePanelContentInsets(
            NSEdgeInsets(top: 0, left: 0, bottom: verticalOffset, right: 0)
        )
        let rect = NSRect(
            x: round(frame.minX + horizontalInset),
            y: round(frame.minY),
            width: round(adjustedWidth),
            height: round(windowHeight + verticalOffset)
        )
        window?.setFrame(rect, display: true)
        if PreviewWindowController.isInitialized {
            PreviewWindowController.shared.syncPosition(relativeTo: window)
        }
    }

    func layoutToSide(screen: NSScreen? = nil) {
        let targetScreen = screen ?? activeScreen()
        guard let screen = targetScreen else { return }
        let frame = screen.visibleFrame
        let inset = Const.verticalWindowInset
        let panelWidth = Const.verticalWindowWidth
        let panelHeight = max(frame.height - inset * 2, 200)
        let x: CGFloat
        let contentInsets: NSEdgeInsets
        if vm.verticalPanelSide == .left {
            x = frame.minX
            contentInsets = NSEdgeInsets(top: 0, left: inset, bottom: 0, right: 0)
        } else {
            x = frame.maxX - panelWidth - inset
            contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: inset)
        }
        viewController.updatePanelContentInsets(contentInsets)
        let rect = NSRect(
            x: round(x),
            y: round(frame.minY + inset),
            width: round(panelWidth + inset),
            height: round(panelHeight)
        )
        window?.setFrame(rect, display: true)
        if PreviewWindowController.isInitialized {
            PreviewWindowController.shared.syncPosition(relativeTo: window)
        }
    }

    private func activeScreen() -> NSScreen? {
        #if DEBUG
        if Self.isStaged { return NSScreen.screens.max { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond } }
        #endif
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return screen
        }
        return NSScreen.main
    }

    private func targetScreenForPanel() -> NSScreen? {
        activeScreen()
    }

    private func screenForApplication(_ app: NSRunningApplication) -> NSScreen? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infoList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        var bestScreen: NSScreen?
        var bestArea: CGFloat = 0

        for info in infoList {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  pid == app.processIdentifier else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            guard layer == 0 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: CGFloat] else { continue }

            let bounds = CGRect(
                x: boundsDict["X"] ?? 0,
                y: boundsDict["Y"] ?? 0,
                width: boundsDict["Width"] ?? 0,
                height: boundsDict["Height"] ?? 0
            )

            for screen in NSScreen.screens {
                let intersection = bounds.intersection(screen.frame)
                guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else { continue }
                let area = intersection.width * intersection.height
                if area > bestArea {
                    bestArea = area
                    bestScreen = screen
                }
            }
        }

        return bestScreen
    }

    private func isPanelVisible(_ win: NSWindow) -> Bool {
        win.isVisible
    }

    private func visiblePanelFrame(in win: NSWindow) -> NSRect {
        var frame = win.frame
        let inset = panelScreenEdgeGutter

        if vm.layoutMode == .vertical {
            frame.size.width = max(frame.width - inset, 1)
            if vm.verticalPanelSide == .left {
                frame.origin.x += inset
            }
        } else {
            frame.origin.y += inset
            frame.size.height = max(frame.height - inset, 1)
        }

        return frame
    }

    private func shouldActivateForPanel() -> Bool {
        // Always activate to ensure the panel receives focus and keyboard events.
        true
    }

    private func updateCollectionBehavior() {
        guard let win = window else { return }
        #if DEBUG
        if Self.isStaged {
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            return
        }
        #endif
        // Keep desktop and full-screen paths consistent to reduce compositor work.
        win.collectionBehavior = [.fullScreenAuxiliary, .stationary, vm.isPanelPinned ? .canJoinAllSpaces : .moveToActiveSpace]
    }

    private func setDockSuppressed(_ suppressed: Bool) {
        if suppressed {
            guard previousPresentationOptions == nil else { return }
            previousPresentationOptions = NSApp.presentationOptions
            var options = NSApp.presentationOptions
            options.insert(.hideDock)
            NSApp.presentationOptions = options
        } else {
            guard let previous = previousPresentationOptions else { return }
            NSApp.presentationOptions = previous
            previousPresentationOptions = nil
        }
    }

    private func scheduleDockSuppression(_ suppressed: Bool, delay: TimeInterval) {
        dockWorkItem?.cancel()
        if suppressed, !DeckUserDefaults.hideDockWhenPanelActive {
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let win = self.window else { return }
            if suppressed {
                guard win.isVisible else { return }
            } else {
                guard !win.isVisible else { return }
            }
            self.setDockSuppressed(suppressed)
        }
        dockWorkItem = work
        if delay <= 0 {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    // MARK: - Panel Resize (Horizontal Mode)

    func startResizeMonitoring() {
        guard localResizeMouseMonitor == nil else { return }
        localResizeMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.handleResizeEvent(event)
        }
    }

    func stopResizeMonitoring() {
        if let monitor = localResizeMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localResizeMouseMonitor = nil
        }
        if isResizing || isHoveringResizeZone {
            isResizing = false
            isHoveringResizeZone = false
            NSCursor.arrow.set()
        }
    }

    private func isMouseInResizeZone(_ mouseLocation: NSPoint) -> Bool {
        guard let win = window, vm.layoutMode == .horizontal else { return false }
        let frame = visiblePanelFrame(in: win)
        let topEdge = frame.maxY
        let handleHeight = Const.resizeHandleHeight
        return mouseLocation.x >= frame.minX &&
               mouseLocation.x <= frame.maxX &&
               mouseLocation.y >= (topEdge - handleHeight) &&
               mouseLocation.y <= (topEdge + handleHeight)
    }

    private func handleResizeEvent(_ event: NSEvent) -> NSEvent? {
        // A menu may reach over the edge of the panel, and takes the clicks there.
        guard vm.layoutMode == .horizontal, isResizing || !PanelMenu.shared.isOpen else { return event }

        let mouseLocation = NSEvent.mouseLocation

        switch event.type {
        case .mouseMoved:
            let inZone = isMouseInResizeZone(mouseLocation)
            if inZone != isHoveringResizeZone {
                isHoveringResizeZone = inZone
                if inZone {
                    NSCursor.resizeUpDown.set()
                } else if !isResizing {
                    NSCursor.arrow.set()
                }
            }

        case .leftMouseDown:
            if isMouseInResizeZone(mouseLocation) {
                isResizing = true
                resizeDragStartY = mouseLocation.y
                resizeDragStartHeight = windowHeight
                NSCursor.resizeUpDown.set()
                return nil
            }

        case .leftMouseDragged:
            if isResizing {
                // Mouse moves up → deltaY positive → height increases
                let deltaY = mouseLocation.y - resizeDragStartY
                let newHeight = min(
                    max(resizeDragStartHeight + deltaY, Const.minHorizontalPanelHeight),
                    Const.maxHorizontalPanelHeight
                )
                if let screen = activeScreen() {
                    let maxScreenHeight = screen.frame.height * 0.85
                    let clampedHeight = min(newHeight, maxScreenHeight)
                    applyResizedHeight(clampedHeight)
                } else {
                    applyResizedHeight(newHeight)
                }
                NSCursor.resizeUpDown.set()
                return nil
            }

        case .leftMouseUp:
            if isResizing {
                isResizing = false
                let finalHeight = vm.horizontalPanelHeight
                DeckUserDefaults.horizontalPanelHeight = Double(finalHeight)
                NSCursor.arrow.set()
                return nil
            }

        default:
            break
        }

        return event
    }

    private func applyResizedHeight(_ newHeight: CGFloat) {
        guard let win = window else { return }
        let currentFrame = win.frame
        // Grow upward: keep the bottom edge fixed (origin.y unchanged), only increase height
        let newFrame = NSRect(
            x: currentFrame.origin.x,
            y: currentFrame.origin.y,
            width: currentFrame.width,
            height: newHeight + panelScreenEdgeGutter
        )
        vm.horizontalPanelHeight = newHeight
        win.setFrame(newFrame, display: true)
        if PreviewWindowController.isInitialized {
            PreviewWindowController.shared.syncPosition(relativeTo: win)
        }
    }


    // MARK: - Deferred Cleanup

    private func scheduleDeferredCleanup() {
        cancelDeferredCleanup()
        deferredCleanupTask = Task(priority: .utility) { [weak self] in
            defer { if !Task.isCancelled { self?.deferredCleanupTask = nil } }
            try? await Task.sleep(for: .milliseconds(600), tolerance: .milliseconds(75))
            do {
                guard !Task.isCancelled, let self, self.window?.isVisible == false else { return }
                if let win = self.window {
                    ScrollGestureGuard.shared.endAllScrolling(in: win)
                }
                self.viewController.releasePanelContentForMemory()
                ClipItemCardView.clearPanelVisualCaches()
                PreviewOverlayView.clearPanelVisualCaches()
                LinkMetadataService.clearArtworkCachesIfInitialized()
                self.dataStore.clearTransientVisualCachesForPanelDismiss()
                PreviewWindowController.releaseResourcesIfInitialized()
                DeckPanelTooltipController.releaseResourcesIfInitialized()
                SearchRulePickerPanelController.releaseResourcesIfInitialized()
                if let win = self.window, !win.isVisible {
                    win.setFrame(NSRect(origin: win.frame.origin, size: NSSize(width: 1, height: 1)), display: false)
                }
                CATransaction.flush()
                if !self.isAuthenticating {
                    self.dataStore.purgeMissingFileItems()
                    self.dataStore.clearExpiredData()
                }
            }
            // Return freed heap pages after the panel has stayed closed.
            try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(100))
            guard !Task.isCancelled, self?.window?.isVisible == false else { return }
            await Self.releaseAllocatorMemory()
        }
    }

    @concurrent nonisolated private static func releaseAllocatorMemory() async {
        guard !Task.isCancelled else { return }
        SemanticSearchService.shared.releaseEmbeddingsForClosedPanel()
        guard !Task.isCancelled else { return }
        malloc_zone_pressure_relief(nil, 0)
    }

    private func cancelDeferredCleanup() {
        deferredCleanupTask?.cancel()
        deferredCleanupTask = nil
    }
    
    func toggleWindow(_ completionHandler: (() -> Void)? = nil) {
        guard window != nil else { return }

        if isAuthenticating || restoreFocusForPaste {
            completionHandler?()
            return
        }
        if isAnimating {
            switch pendingPresentation {
            case nil: pendingPresentation = .toggle
            case .toggle: pendingPresentation = nil
            case .set: break
            }
            completionHandler?()
            return
        }

        // The shortcut brings a panel that stays open back to the keyboard, and closes it from there.
        if vm.isPanelPinned, let win = window, !win.isKeyWindow || !win.isOnActiveSpace {
            activateApp()
            win.makeKeyAndOrderFront(nil)
            completionHandler?()
            return
        }

        let shouldPresent = !viewController.isPresented
        if shouldPresent {
            setPresented(true, animated: true, completionHandler)
        } else {
            dismissPanelAndRestoreFocus(completionHandler)
        }
    }

    #if DEBUG
    func forgetPreApp() { preApp = nil }
    #endif

    /// Shows the panel, also when it is just closing.
    func showIfClosed() {
        guard !isAuthenticating, isAnimating || !viewController.isPresented else { return }
        // Opening Deck again has brought it to the front already. An app without a menu bar may have been there before.
        reopenedFrom = ClipboardService.shared.lastContentApplication ?? NSWorkspace.shared.menuBarOwningApplication
        setPresented(true, animated: true)
    }

    private func applyPendingPresentation() {
        guard !isAnimating else { return }
        defer { reopenedFrom = nil }
        guard let pending = pendingPresentation else { return }
        pendingPresentation = nil
        switch pending {
        case .toggle:
            toggleWindow()
        case .set(let presented):
            if presented != viewController.isPresented {
                setPresented(presented, animated: true)
            }
        }
    }

    func dismissPanelAndRestoreFocus(forPasteDelivery: Bool = false, _ completionHandler: (() -> Void)? = nil) {
        guard let win = window, isPanelVisible(win) else {
            completionHandler?()
            return
        }
        restoreFocusAfterDismiss = true
        restoreFocusForPaste = restoreFocusForPaste || forPasteDelivery
        if let completionHandler {
            pendingDismissRestoreCompletions.append(completionHandler)
        }
        setPresented(false, animated: true)
    }
    
    /// Closes the panel, or leaves it open if it is pinned, and goes back to the app that a paste is for.
    func returnToPreviousApp(_ completionHandler: (() -> Void)? = nil) {
        guard vm.isPanelPinned else {
            dismissPanelAndRestoreFocus(forPasteDelivery: true, completionHandler)
            return
        }
        _ = activateTargetApplication(preApp, forPasteDelivery: true)
        completionHandler?()
    }

    /// The panel stays open while other apps are used, on every Space, until it is closed, unpinned or the Mac is
    /// locked with Touch ID protection on.
    func setPinned(_ pinned: Bool) {
        guard pinned != vm.isPanelPinned else { return }
        vm.isPanelPinned = pinned
        applyWindowLevelPreference()
        if PreviewWindowController.isInitialized {
            PreviewWindowController.shared.applyWindowLevelPreference()
        }
        updateCollectionBehavior()
        // What is seen from now on belongs to the window that is below the panel now.
        if !pinned, let window { adaptiveBackdropWindow = PanelBackdropLuminanceMonitor.windowBelow(window.frame) }

        let workspace = NSWorkspace.shared.notificationCenter
        pinnedObservers.forEach { workspace.removeObserver($0); DistributedNotificationCenter.default().removeObserver($0) }
        pinnedObservers = []
        guard pinned else { return }
        pinnedObservers.append(workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let app, app != .current else { return }
                self?.preApp = app
            }
        })
        let close: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard DeckUserDefaults.securityModeEnabled else { return }
                self?.setPresented(false, animated: false)
            }
        }
        pinnedObservers.append(workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: close))
        pinnedObservers.append(workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: close))
        pinnedObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: close
        ))
    }

    /// Closes the panel unless it stays open, then goes on.
    func closeUnlessPinned(_ completionHandler: @escaping () -> Void) {
        if vm.isPanelPinned {
            completionHandler()
        } else {
            setPresented(false, animated: true, completionHandler)
        }
    }

    func setProcessingMode(_ processing: Bool) {
        isProcessingData = processing
    }
    
    func setPresented(_ presented: Bool, animated: Bool, _ completionHandler: (() -> Void)? = nil) {
        guard let win = window else { return }
        
        if isAnimating {
            let target = presented && !restoreFocusForPaste
            pendingPresentation = target == viewController.isPresented ? nil : .set(target)
            completionHandler?()
            return
        }
        
        if presented {
            if let frontmost = NSWorkspace.shared.frontmostApplication,
               frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
                pendingPreApp = frontmost
            } else {
                pendingPreApp = reopenedFrom
            }
            reopenedFrom = nil
            if isProcessingData {
                pendingPreApp = nil
                completionHandler?()
                return
            }
            
            if DeckUserDefaults.securityModeEnabled {
                isAuthenticating = true
                Task {
                    let authenticated = await SecurityService.shared.authenticate()
                    
                    await MainActor.run {
                        self.isAuthenticating = false
                        if authenticated {
                            self.justAuthenticated = true
                            self.showPanel(win: win, animated: animated, completionHandler: completionHandler)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                self.justAuthenticated = false
                            }
                        } else {
                            self.pendingPreApp = nil
                            completionHandler?()
                        }
                    }
                }
            } else {
                showPanel(win: win, animated: animated, completionHandler: completionHandler)
            }
        } else {
            stopAdaptiveAppearanceMonitoring()
            ClipItemThumbnailDecodeGate.shared.beginPanelClose()
            PanelMinuteClock.shared.stop()
            ScrollGestureGuard.shared.endAllScrolling(in: win)
            setPinned(false)
            endClipItemDragWindowLevelRelaxation()
            if PreviewWindowController.isInitialized {
                PreviewWindowController.shared.hide()
            }
            PanelMenu.shared.close()
            vm.resetTitleEditing()

            let pendingRestore = vm.consumePendingRestore(maxAge: 5.0)
            if let pendingFocus = pendingRestore.0, pendingFocus == vm.focusArea {
                lastFocusArea = pendingFocus
            } else {
                lastFocusArea = vm.focusArea
            }
            if let pendingInsertMode = pendingRestore.1 {
                lastVimInsertMode = pendingInsertMode
            } else {
                lastVimInsertMode = vm.isVimInsertModeActive
            }

            isAnimating = true
            dockWorkItem?.cancel()
            stopDismissMonitoring()
            stopResizeMonitoring()
            win.ignoresMouseEvents = true
            discardMarkedTextIfNeeded(in: win)
            win.endEditing(for: nil)
            win.makeFirstResponder(nil)
            vm.cancelPendingSearch()
            dataStore.cancelSupersededSearch()
            viewController.setPresented(false, animated: animated) { [weak self] in
                guard let self = self else { return }
                if let win = self.window {
                    ScrollGestureGuard.shared.endAllScrolling(in: win)
                    win.orderOut(nil)
                }
                self.scheduleDockSuppression(false, delay: self.dockShowDelay)
                self.dataStore.setPanelActive(false)
                self.scheduleDeferredCleanup()
                self.isAnimating = false

                if self.restoreFocusAfterDismiss {
                    let forPaste = self.restoreFocusForPaste
                    self.restoreFocusAfterDismiss = false
                    self.restoreFocusForPaste = false
                    self.restorePreviousAppFocus(forPasteDelivery: forPaste)
                    self.flushPendingDismissRestoreCompletions()
                }
                self.overlayGuard.resetContextMenusForDismiss()

                completionHandler?()
                
                self.applyPendingPresentation()
            }
        }
    }

    private func restorePreviousAppFocus(forPasteDelivery: Bool = false) {
        _ = activateTargetApplication(preApp, forPasteDelivery: forPasteDelivery)
    }

    private func flushPendingDismissRestoreCompletions() {
        guard !pendingDismissRestoreCompletions.isEmpty else { return }
        let completions = pendingDismissRestoreCompletions
        pendingDismissRestoreCompletions.removeAll()
        completions.forEach { $0() }
    }

    private func discardMarkedTextIfNeeded(in win: NSWindow) {
        if let textView = win.firstResponder as? NSTextView {
            textView.inputContext?.discardMarkedText()

            let markedRange = textView.markedRange()
            guard markedRange.location != NSNotFound, markedRange.length > 0 else { return }

            if textView.shouldChangeText(in: markedRange, replacementString: "") {
                textView.textStorage?.replaceCharacters(in: markedRange, with: "")
                textView.didChangeText()
            }

            let clampedLocation = min(markedRange.location, (textView.string as NSString).length)
            textView.setSelectedRange(NSRange(location: clampedLocation, length: 0))
            textView.unmarkText()
            return
        }

        NSTextInputContext.current?.discardMarkedText()
    }
    
    private func showPanel(win: NSWindow, animated: Bool, completionHandler: (() -> Void)?) {
        cancelDeferredCleanup()
        ClipItemThumbnailDecodeGate.shared.reopenPanel()
        CardSurfacePool.shared.reopen()
        CardTextSurfacePool.shared.reopen()
        PanelMinuteClock.shared.start()
        let startInInsertMode = DeckUserDefaults.vimNavigationEnabled && DeckUserDefaults.vimStartInInsertMode

        vm.resetSearchState()
        vm.focusArea = .history
        vm.isVimInsertModeActive = startInInsertMode
        vm.pendingSearchCharacter = nil
        vm.suppressSearchFocus(for: 0.15)
        vm.notePanelWillPresent()
        dataStore.notePanelWillPresent()
        CloudSyncService.shared.refresh()
        CloudSyncService.shared.wakeNearbyDevices()
        discardMarkedTextIfNeeded(in: win)
        win.makeFirstResponder(nil)

        let capturedPreApp = pendingPreApp
        pendingPreApp = nil
        preApp = resolvePreAppForShow(pending: capturedPreApp, currentFrontmost: NSWorkspace.shared.frontmostApplication, previous: preApp)
        ContextAwareService.shared.primeContext(with: preApp)
        let targetScreen = targetScreenForPanel()
        updateAdaptiveInitialPageSizeHint(for: targetScreen)
        // If we still have a tiny warm cache, apply it before the window becomes visible.
        // This avoids reopening into a blank panel without committing a fresh DB snapshot mid-animation.
        dataStore.primePresentationCacheIfNeeded()
        // Keep warm cards stable during the slide. A cold panel needs its first page as soon as it arrives.
        dataStore.prepareInitialData(commitWhenReady: !animated || dataStore.items.isEmpty)
        updateCollectionBehavior()
        layoutPanel(screen: targetScreen)
        prepareAdaptiveAppearanceForPresentation(on: win, targetScreen: targetScreen)
        viewController.prepareForPresentationAnimation(animated: animated)
        startAdaptiveAppearanceMonitoring(on: win)
        win.ignoresMouseEvents = false
        startDismissMonitoring()
        startResizeMonitoring()

        // Activate + key before animating, to avoid the "panel shows but doesn't have focus yet" stall.
        ignoreResignUntil = ProcessInfo.processInfo.systemUptime + resignIgnoreIntervalAfterPresent
        activateApp()
        makeKeyAndOrderFront(win)

        // Keep this for fullscreen/Space edge cases.
        win.orderFrontRegardless()

        isAnimating = true
        viewController.setPresented(true, animated: animated) { [weak self] in
            guard let self = self else { return }
            self.isAnimating = false
            self.scheduleDockSuppression(true, delay: self.dockHideDelay)

            DispatchQueue.main.async { [weak self] in
                guard let self, self.viewController.isPresented else { return }

                // Mark panel active only once the panel is fully presented.
                self.dataStore.setPanelActive(true)
                self.vm.flushPendingSearch()

                // Only re-activate if needed; redundant activation calls can feel like a micro-stall.
                if !NSApp.isActive {
                    self.activateApp()
                }
                if !win.isKeyWindow {
                    self.makeKeyAndOrderFront(win)
                }

                if self.vm.focusArea != .search {
                    win.makeFirstResponder(nil)
                } else {
                    self.vm.refreshSearchFocus()
                }
            }

            completionHandler?()

            self.applyPendingPresentation()
        }
    }

    private func makeKeyAndOrderFront(_ win: NSWindow) {
        #if DEBUG
        if Self.isStaged { return }
        #endif
        win.makeKeyAndOrderFront(nil)
    }

    private func activateApp() {
        #if DEBUG
        if Self.isStaged || MemOptIsolation.isActive { return }
        #endif
        if #available(macOS 14.0, *) {
            _ = NSRunningApplication.current.activate(options: [.activateAllWindows])
        } else {
            _ = NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func startDismissMonitoring() {
        guard globalMouseMonitor == nil else { return }
        #if DEBUG
        if Self.isStaged || MemOptIsolation.isActive { return }
        #endif

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            // Use global mouse location to avoid mixed window/screen coordinates on multi-display setups.
            let clickPoint = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleOutsideClick(at: clickPoint)
            }
        }
    }

    private func stopDismissMonitoring() {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
    }

    private func startClipItemDragEndMonitoring() {
        if dragEndGlobalMonitor == nil {
            dragEndGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.endClipItemDragWindowLevelRelaxation()
                }
            }
        }

        if dragEndLocalMonitor == nil {
            dragEndLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyDown]) { [weak self] event in
                if event.type == .leftMouseUp || (event.type == .keyDown && event.keyCode == 53) {
                    self?.endClipItemDragWindowLevelRelaxation()
                }
                return event
            }
        }
    }

    private func stopClipItemDragEndMonitoring() {
        if let monitor = dragEndGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            dragEndGlobalMonitor = nil
        }

        if let monitor = dragEndLocalMonitor {
            NSEvent.removeMonitor(monitor)
            dragEndLocalMonitor = nil
        }
    }

    @MainActor
    private func handleOutsideClick(at clickPoint: NSPoint) {
        guard let win = window else { return }
        let insidePanel = visiblePanelFrame(in: win).contains(clickPoint)
        let insidePreview = PreviewWindowController.isInitialized && PreviewWindowController.shared.isPointInside(clickPoint)
        let textEditorOpen = TextEditorWindow.shared.isOpen
        let insideTextEditor = textEditorOpen && TextEditorWindow.shared.contains(clickPoint)
        let canAttemptEditorClose = win.isVisible
            && !isAuthenticating
            && !justAuthenticated
            && !vm.isPanelPinned
            && !vm.isShowingDeleteConfirm
            && overlayGuard.activeMenuCount == 0
            && textEditorOpen
            && !insideTextEditor
            && !insidePanel
        let shouldDismiss = overlayGuard.shouldAllowOutsideClickDismiss(
            isPanelVisible: win.isVisible,
            isAuthenticating: isAuthenticating,
            justAuthenticated: justAuthenticated,
            isPinned: vm.isPanelPinned,
            isShowingDeleteConfirm: vm.isShowingDeleteConfirm,
            isPointInsidePanel: insidePanel,
            isPointInsidePreview: insidePreview,
            isTextEditorOpen: textEditorOpen,
            isPointInsideTextEditor: insideTextEditor,
            canCloseUnchangedTextEditor: canAttemptEditorClose ? TextEditorWindow.shared.closeIfUnchanged() : false
        )
        guard shouldDismiss else { return }

        DispatchQueue.main.async { [weak self] in
            self?.dismissPanelAndRestoreFocus()
        }
    }
}

extension MainWindowController: NSWindowDelegate {
    func windowDidResignKey(_ notification: Notification) {
        var isolatedBypass = false
        #if DEBUG
        // An isolated check runs beside a person who uses the Mac: it decides itself when the panel loses the keyboard.
        isolatedBypass = MemOptIsolation.isActive && notification.object != nil
        #endif
        // The person went elsewhere: the menu never has the keyboard itself, and must not keep the panel open.
        PanelMenu.shared.close()
        let withinGrace = NSApp.isActive && ProcessInfo.processInfo.systemUptime < ignoreResignUntil
        guard overlayGuard.shouldAllowResignKeyDismiss(
            isIsolatedCheckBypass: isolatedBypass,
            isAuthenticating: isAuthenticating,
            justAuthenticated: justAuthenticated,
            isPinned: vm.isPanelPinned,
            isShowingDeleteConfirm: vm.isShowingDeleteConfirm,
            isAnimating: isAnimating,
            isWithinGracePeriod: withinGrace,
            isPresented: viewController.isPresented
        ) else { return }
        // Use the same dismiss path as ESC/history close so focus can be restored
        // when Deck remains frontmost after an ultra-fast close sequence.
        dismissPanelAndRestoreFocus()
    }
}
