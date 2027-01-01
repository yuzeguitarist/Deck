// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Darwin

/// Shows and hides the chat window and gives it its place. A bar to begin with, it grows into the
/// conversation; what is said in it goes on while it is hidden.
final class AIChatWindowController: NSWindowController, NSWindowDelegate {
    static let shared = AIChatWindowController()
    /// The window once it was made; asking does not make it.
    private(set) static weak var existing: AIChatWindowController?

    let model: AIChatModel
    let panel: AIChatPanel
    private var _content: AIChatPanelView?
    private var _surface: AIChatSurfaceView?
    var content: AIChatPanelView { ensureViews().content }
    var surface: AIChatSurfaceView { ensureViews().surface }

    /// Whether the window is there, as the person sees it: one that fades out is not.
    private(set) var isShown = false
    /// Whether the window is, or grows into, more than the bar.
    private var isConversation = false
    private var placement = AIChatPlacement(in: .zero)
    private var spring: AIChatSpring?
    private var timer: AIChatFrameTimer?
    private var isMovingItself = false
    private var screens: [CGRect] = []
    /// What the window was when the person began to pull at its edges.
    private var pulled: CGRect?
    private var settling: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var viewReleaseTask: Task<Void, Never>?
    private var isObservingSystemNotifications = false
    private var hiddenAt = Date.distantPast
    /// Release the heavy SwiftUI NSHostingView + font glyph cache tree shortly after hiding
    /// (preserving instant repeat open within the grace window).
    private static let hiddenViewReleaseDelay: TimeInterval = 0.75
    /// The app the person used last, apart from this one.
    private var previousApp: NSRunningApplication? {
        didSet { model.targetApp = previousApp }
    }

    /// A chat that was put away for longer than this is not the one to come back to.
    private static let chatLifetime: TimeInterval = 10 * 60

    /// - Parameter panel: Takes the place of the window in checks.
    init(model: AIChatModel = AIChatModel(), panel: @MainActor (AIChatModel) -> AIChatPanel = AIChatPanel.init) {
        self.model = model
        self.panel = panel(model)
        let initialContent = AIChatPanelView(model: model)
        let initialSurface = AIChatSurfaceView(content: initialContent)
        self._content = initialContent
        self._surface = initialSurface
        super.init(window: self.panel)
        Self.existing = self
        self.panel.contentView = initialSurface
        self.panel.delegate = self
        initialContent.edges.onPull = { [weak self] in self?.pull(at: $0, by: $1) }
        model.onLayoutChange = { [weak self] in self?.update() }
        model.onClose = { [weak self] in self?.hide(returnsFocus: $0) }
        model.onQuestion = { [weak self] in self?.appear() }
        remember(NSWorkspace.shared.frontmostApplication)
    }

    deinit {
        settling?.cancel()
        expiry?.cancel()
        viewReleaseTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        let ownedPanel = panel
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                ownedPanel.delegate = nil
                ownedPanel.contentView = nil
                ownedPanel.close()
            }
        }
        malloc_zone_pressure_relief(nil, 0)
    }

    @discardableResult
    private func ensureViews(scheduleReleaseIfHidden: Bool = true) -> (content: AIChatPanelView, surface: AIChatSurfaceView) {
        if let content = _content, let surface = _surface {
            if panel.contentView !== surface {
                panel.contentView = surface
            }
            if scheduleReleaseIfHidden, !isShown {
                scheduleHiddenViewRelease()
            }
            return (content, surface)
        }
        let createdContent = AIChatPanelView(model: model)
        let createdSurface = AIChatSurfaceView(content: createdContent)
        createdContent.edges.onPull = { [weak self] in self?.pull(at: $0, by: $1) }
        _content = createdContent
        _surface = createdSurface
        panel.contentView = createdSurface
        if scheduleReleaseIfHidden, !isShown {
            scheduleHiddenViewRelease()
        }
        return (createdContent, createdSurface)
    }

    private func scheduleHiddenViewRelease() {
        viewReleaseTask?.cancel()
        viewReleaseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.hiddenViewReleaseDelay))
            guard !Task.isCancelled else { return }
            self?.releaseViewsIfHiddenAndIdle()
        }
    }

    private func releaseViewsIfHiddenAndIdle() {
        guard !isShown else { return }
        // Keep the SwiftUI composer/transcript alive while hidden if a draft or active stream exists.
        guard !model.hasText && !model.isAnyThreadAnswering else { return }
        panel.orderOut(nil)
        panel.contentView = nil
        panel.setFrame(NSRect(origin: panel.frame.origin, size: NSSize(width: 1, height: 1)), display: false)
        _surface = nil
        _content = nil
        malloc_zone_pressure_relief(nil, 0)
    }

    private func installSystemNotificationObservers() {
        guard !isObservingSystemNotifications else { return }
        isObservingSystemNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    private func removeSystemNotificationObservers() {
        guard isObservingSystemNotifications else { return }
        isObservingSystemNotifications = false
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    /// The window stays while the person works in other apps.
    @objc private func appActivated(_ notification: Notification) {
        remember(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
    }

    /// The login window, the Dock and their like come to the front as well, but nobody works in them.
    private func remember(_ app: NSRunningApplication?) {
        guard let app, app.activationPolicy == .regular, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        previousApp = app
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    // MARK: - Showing and hiding

    /// Whether the chat is on screen, writes, holds a draft, or may still be called back as it is.
    var isInUse: Bool {
        isShown || model.hasText || model.isAnyThreadAnswering || Date().timeIntervalSince(hiddenAt) < Self.chatLifetime
    }

    func toggle() {
        // On screen but behind something, or without the keyboard, it is called, not sent away.
        if isShown, panel.isKeyWindow, NSApp.isActive { hide() } else { show() }
    }

    func show() {
        if !isShown {
            prepareToShow()
            AIAccountStore.shared.refreshAll()
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        model.focusField()
        fadeIn()
    }

    func fadeIn() {
        if panel.alphaValue == 0 { surface.comeCloser() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = AIChatMotion.isReduced ? 0 : 0.14
            panel.animator().alphaValue = 1
        }
    }

    /// Comes back with a question, without taking the keyboard from what the person is doing.
    private func appear() {
        guard !isShown, model.isExpanded, hiddenAt != .distantPast else { return }
        prepareToShow()
        panel.orderFrontRegardless()
        fadeIn()
    }

    /// Starts a new chat about a clip.
    func showForClipboardItem(_ item: ClipboardItem) {
        MainWindowController.shared.dismissPanelAndRestoreFocus { [weak self] in
            guard let self else { return }
            self.model.startNew()
            if AIChatAttachment.canAttach(item) { self.model.attach(item) }
            self.show()
        }
    }

    func configureWindowSharing() {
        guard isWindowLoaded else { return }
        let sharing: NSWindow.SharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
        panel.sharingType = sharing
        // Propagate to open child windows (AIChatMenuLevel / AIChatTips) so screen-share hiding takes effect immediately.
        for child in panel.childWindows ?? [] {
            child.sharingType = sharing
        }
    }

    /// Everything before the window comes to the front: whose place it takes, which chat it shows and where.
    func prepareToShow(at time: Date = Date()) {
        viewReleaseTask?.cancel()
        viewReleaseTask = nil
        _ = ensureViews(scheduleReleaseIfHidden: false)
        if previousApp?.isTerminated == true { previousApp = nil }
        remember(NSWorkspace.shared.frontmostApplication)
        installSystemNotificationObservers()
        expiry?.cancel()
        if time.timeIntervalSince(max(hiddenAt, model.thread.lastActivity)) > Self.chatLifetime { model.startAfresh() }
        isShown = true
        model.readRecentClips()
        if let screen = NSScreen.main ?? NSScreen.screens.first { place(on: screen) }
        configureWindowSharing()
        panel.alphaValue = 0
    }

    func place(on screen: NSScreen) {
        screens = Self.currentScreens
        placement = AIChatPlaces.placement(on: screen)
        update(on: screen, isAnimated: false)
    }

    /// Puts the window away. Its chat stays, and an answer that is being written is finished.
    func hide(returnsFocus: Bool = true) {
        guard isShown else { return }
        isShown = false
        finishMoving()
        settling?.cancel()
        settling = nil
        removeSystemNotificationObservers()
        AIChatTips.shared.hide()
        model.history.finishDeleting()
        hiddenAt = Date()
        // A chat nobody comes back to is put down; it is in the history.
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.chatLifetime))
            if !Task.isCancelled {
                self?.model.startAfresh()
                self?.releaseViewsIfHiddenAndIdle()
            }
        }
        scheduleHiddenViewRelease()
        // The keyboard goes back to the app it was taken from, unless it is somewhere else already.
        if returnsFocus, panel.isKeyWindow, NSApp.isActive, let previousApp, !previousApp.isTerminated {
            NSApp.yieldActivation(to: previousApp)
            previousApp.activate()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = AIChatMotion.isReduced ? 0 : 0.1
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Not when it was called back in the meantime.
                if let self, !self.isShown {
                    self.panel.orderOut(nil)
                    malloc_zone_pressure_relief(nil, 0)
                }
            }
        }
    }

    // MARK: - Place and size

    private var historyWidth: CGFloat { model.isHistoryShown ? AIChatPlacement.historyWidth : 0 }

    private func update() {
        guard isShown, let screen = panel.screen ?? NSScreen.main else { return }
        update(on: screen, isAnimated: isShown)
    }

    /// Gives every part its size and takes the window to its place.
    private func update(on screen: NSScreen, isAnimated: Bool) {
        let visible = screen.visibleFrame
        let frame = model.isHistoryShown ? placement.withHistory(in: visible) : placement.conversation(in: visible)
        if model.isExpanded {
            arrange(frame)
            move(to: place(of: frame), isAnimated: isAnimated)
        } else {
            // A conversation that folds up keeps its size until it is gone.
            let width = placement.bar(height: 0, in: visible).width
            let bar = placement.bar(height: content.prepareComposer(in: width), in: visible)
            if !isAnimated { content.prepareConversation(frame.size) }
            move(to: place(of: bar), isAnimated: isAnimated)
        }
    }

    private func arrange(_ frame: CGRect) {
        let size = CGSize(width: frame.width - historyWidth, height: frame.height)
        _ = content.prepareComposer(in: size.width)
        content.prepareConversation(size)
    }

    /// Everything at its place in a window of `frame`, which its parts are ready for.
    private func place(of frame: CGRect) -> AIChatSpring.Place {
        let field = content.composer.layoutOfText
        return AIChatSpring.Place(
            frame: frame, center: frame.minX + historyWidth + (frame.width - historyWidth) / 2, field: field.height, text: field.text.origin
        )
    }

    private var currentPlace: AIChatSpring.Place {
        AIChatSpring.Place(
            frame: panel.surfaceFrame, center: panel.surfaceFrame.minX + content.middle, field: content.fieldHeight, text: content.composer.textOrigin
        )
    }

    private func move(to target: AIChatSpring.Place, isAnimated: Bool) {
        // Only a conversation can be resized.
        content.edges.isEnabled = model.isExpanded
        let current = currentPlace
        let isTyping = isConversation == model.isExpanded && target.frame.origin == current.frame.origin && target.frame.width == current.frame.width
        isConversation = model.isExpanded
        guard isAnimated, !AIChatMotion.isReduced else {
            stopMoving()
            stand(at: target)
            return
        }
        guard (spring?.target ?? current) != target else { return }
        if spring == nil {
            spring = AIChatSpring(from: current, to: target, response: isTyping ? AIChatSpring.typing : AIChatSpring.opening)
            timer = AIChatFrameTimer(in: surface) { [weak self] in self?.advance(by: $0) ?? false }
        } else {
            spring?.target = target
        }
    }

    /// One frame of the way to the target. Returns whether there are more.
    @discardableResult
    func advance(by time: TimeInterval) -> Bool {
        guard var spring else { return false }
        let hasArrived = spring.advance(by: time)
        self.spring = hasArrived ? nil : spring
        if hasArrived { timer = nil }
        // Whole points, so nothing in the window lies between two pixels.
        let (place, frame) = (spring.place, spring.place.frame)
        let (left, right, bottom, top) = (frame.minX.rounded(), frame.maxX.rounded(), frame.minY.rounded(), frame.maxY.rounded())
        stand(at: AIChatSpring.Place(
            frame: CGRect(x: left, y: bottom, width: right - left, height: top - bottom), center: place.center.rounded(),
            field: place.field.rounded(), text: CGPoint(x: place.text.x.rounded(), y: place.text.y.rounded())
        ))
        return !hasArrived
    }

    private func stopMoving() {
        timer?.stop()
        timer = nil
        spring = nil
    }

    private func finishMoving() {
        guard let target = spring?.target else { return }
        stopMoving()
        stand(at: target)
    }

    /// The window and everything in it change in the same moment, so what stays in place does not tremble.
    private func stand(at place: AIChatSpring.Place) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isMovingItself = true
        content.middle = place.center - place.frame.minX
        content.fieldHeight = place.field
        content.composer.textOrigin = place.text
        if place.frame != panel.surfaceFrame { panel.surfaceFrame = place.frame }
        content.layoutSubtreeIfNeeded()
        isMovingItself = false
        CATransaction.commit()
    }

    // MARK: - Moved by the person

    func windowDidMove(_ notification: Notification) {
        guard !isMovingItself else { return }
        // Taken by the pointer, it goes where the pointer goes.
        stopMoving()
        placement.follow(panel.surfaceFrame, historyWidth: historyWidth, isConversation: false)
        settle()
    }

    private func pull(at edges: AIChatPlacement.Edges, by distance: CGSize?) {
        guard let distance, let screen = panel.screen ?? NSScreen.main else {
            pulled = nil
            settle()
            return
        }
        stopMoving()
        let start = pulled ?? panel.surfaceFrame
        pulled = start
        let frame = AIChatPlacement.pulled(start, at: edges, by: distance, historyWidth: historyWidth, in: screen.visibleFrame)
        placement.follow(frame, historyWidth: historyWidth, isConversation: true)
        arrange(frame)
        stand(at: place(of: frame))
    }

    /// Once the window is let go, it comes back onto the screen and its place is kept.
    private func settle() {
        settling?.cancel()
        settling = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: .milliseconds(60))
            } while !Task.isCancelled && (NSEvent.pressedMouseButtons & 1 == 1 || self?.panel.isHeldByFinger == true)
            guard !Task.isCancelled, let self, let screen = self.panel.screen ?? NSScreen.main else { return }
            self.update(on: screen, isAnimated: true)
            AIChatPlaces.save(self.placement, on: screen)
        }
    }

    private static var currentScreens: [CGRect] { NSScreen.screens.flatMap { [$0.frame, $0.visibleFrame] } }

    /// Also told when a display only gets lighter or darker, which glass makes it do.
    @objc private func screensChanged() {
        guard isShown, screens != Self.currentScreens, let screen = panel.screen ?? NSScreen.main else { return }
        place(on: screen)
    }
}
