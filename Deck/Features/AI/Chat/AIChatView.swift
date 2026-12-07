// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Root SwiftUI view for the AI chat floating panel.
// Manages the full state machine: Idle → Active → Loading → Resolved.

import SwiftUI
import AppKit
import Combine

struct AIChatView: View {
    @StateObject private var viewModel = AIChatViewModel()
    @State private var scrollRuntime = AIChatScrollRuntime()
    @Environment(\.colorScheme) private var colorScheme
    @State private var sidebarLoadTask: Task<Void, Never>?
    private var panelExpandAnimation: Animation {
        .spring(response: 0.35, dampingFraction: 0.85)
    }

    let presentation: AIChatPanelPresentation
    /// Optional initial attachment injected when opened via right-click menu.
    var initialAttachment: AIMessageAttachment?
    /// Callbacks wired from the window controller.
    var onClose: (() -> Void)?
    var onRequestResize: ((CGFloat, AIChatPanelResizeAnchor) -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            if viewModel.showSidebar {
                AIChatHistorySidebar(viewModel: viewModel)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            mainContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(colorScheme == .dark ? Color.black.opacity(0.50) : Color.white.opacity(0.60))
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(panelExpandAnimation, value: viewModel.showSidebar)
        .onAppear {
            guard presentation.isActive else { return }
            if let att = initialAttachment {
                viewModel.setAttachment(att)
            }
            viewModel.handleExpandedVisibilityChanged()
        }
        .onReceive(NotificationCenter.default.publisher(for: .aiChatNewConversation)) { _ in
            guard presentation.isActive else { return }
            viewModel.newConversation()
        }
        .onReceive(NotificationCenter.default.publisher(for: .aiChatWillClose, object: presentation)) { _ in
            prepareForClose()
        }
        .onChange(of: viewModel.isExpanded) {
            guard presentation.isActive else { return }
            notifyResize()
            viewModel.handleExpandedVisibilityChanged()
        }
        .onChange(of: viewModel.attachment != nil) {
            notifyResize()
        }
        .onReceive(viewModel.composer.$measuredHeight.removeDuplicates()) { height in
            guard !viewModel.isExpanded else { return }
            notifyResize(idleComposerHeight: height)
        }
        .onDisappear {
            prepareForClose()
        }
    }

    // MARK: - Main Content

    @ViewBuilder
    private var mainContent: some View {
        VStack(spacing: 0) {
            if viewModel.isExpanded {
                expandedLayout
            } else {
                idleLayout
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                // Dismiss sidebar search focus when tapping the main content area
                if viewModel.isSidebarSearchFocused {
                    viewModel.isSidebarSearchFocused = false
                    AIChatSidebarSearchState.shared.isFocused = false
                }
            }
        )
    }

    // MARK: - State 1 & 2: Idle / Active (capsule input)

    private var idleLayout: some View {
        VStack(spacing: 6) {
            // Top bar with generous vertical space for larger icons
            topBarRow
                .padding(.bottom, 2)

            AIChatModelLabel(modelName: viewModel.currentModelName)

            AIChatInputView(viewModel: viewModel, presentation: presentation)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }

    // MARK: - State 3 & 4: Loading / Resolved (expanded panel)

    private var expandedLayout: some View {
        VStack(spacing: 0) {
            topBarRow
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)

            Divider()
                .opacity(0.3)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 12) {
                        AIChatTranscriptView(
                            items: viewModel.displayItems,
                            showsStreamingMessage: viewModel.hasStreamingContent,
                            showsPendingAssistant: viewModel.chatState == .loading
                                && !viewModel.hasStreamingContent
                                && viewModel.toolCallStatus == nil,
                            pendingAssistantText: viewModel.compactingStatusText,
                            streamingRenderState: viewModel.streamingRenderState,
                            onCopy: { message in
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(message.content.text, forType: .string)
                            },
                            onRegenerate: {
                                viewModel.regenerate()
                            }
                        )
                        .equatable()

                        if let toolStatus = viewModel.toolCallStatus {
                            AIChatToolCallView(status: toolStatus)
                                .id("toolcall")
                        }

                        if let pending = viewModel.pendingApproval {
                            AIChatToolApprovalView(
                                toolCall: pending,
                                onApprove: { viewModel.approveToolCall() },
                                onReject: { viewModel.rejectToolCall() }
                            )
                            .id("approval")
                        }

                        if let error = viewModel.errorMessage {
                            HStack {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.red)
                                Text(error)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.red.opacity(0.8))
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .id("error")
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("bottom")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                    .background(
                        AIChatScrollObserver(
                            onResolve: { scrollView in
                                updateScrollTracking(with: scrollView)
                            },
                            onBoundsChange: { scrollView in
                                updateScrollTracking(with: scrollView)
                            },
                            onUserScrollAwayFromBottom: { scrollView in
                                scrollRuntime.isPinnedToBottom = isNearBottom(scrollView)
                                viewModel.lockAutoScrollForCurrentReply()
                                scrollRuntime.cancelPendingScroll()
                            }
                        )
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
                .onAppear {
                    scrollRuntime.isPinnedToBottom = true
                    performScrollToBottom(using: proxy, animated: false)
                }
                .modifier(AIChatScrollRequestObserver(requests: viewModel.scrollRequests) { request in
                    handleScrollRequest(request, proxy: proxy)
                })
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
                .opacity(0.3)

            AIChatModelLabel(
                modelName: viewModel.currentModelName,
                contextUsageSnapshot: viewModel.contextUsageSnapshot,
                showsContextUsage: viewModel.shouldShowContextUsageIndicator
            )
                .padding(.horizontal, 5)

            AIChatInputView(viewModel: viewModel, presentation: presentation)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
    }

    // MARK: - Top Bar

    private var topBarRow: some View {
        HStack(spacing: 10) {
            Button {
                handleSidebarToggle()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(TopBarHoverButtonStyle())

            Button(action: { onClose?() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(TopBarHoverButtonStyle())

            AIChatWindowDragRegion()
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .accessibilityHidden(true)

            Button {
                viewModel.newConversation()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(TopBarHoverButtonStyle())
        }
    }

    // MARK: - Helpers

    private func prepareForClose() {
        sidebarLoadTask?.cancel()
        sidebarLoadTask = nil
        scrollRuntime.cancelPendingScroll()
        viewModel.prepareForClose()
    }

    private func notifyResize(idleComposerHeight: CGFloat? = nil) {
        guard presentation.isActive, let onRequestResize else { return }
        let targetHeight: CGFloat
        let anchor: AIChatPanelResizeAnchor
        if viewModel.isExpanded {
            targetHeight = 520
            anchor = .bottomFixed
        } else {
            let composerHeight = idleComposerHeight ?? viewModel.composer.measuredHeight
            let baseHeight: CGFloat = viewModel.attachment != nil ? 160 : 68
            let extraHeight = max(0, composerHeight - AIChatComposerMetrics.minHeight)
            targetHeight = baseHeight + extraHeight
            anchor = .topFixed
        }
        DispatchQueue.main.async {
            onRequestResize(targetHeight, anchor)
        }
    }

    private func handleSidebarToggle() {
        if viewModel.showSidebar {
            sidebarLoadTask?.cancel()
            sidebarLoadTask = nil
            viewModel.cancelSidebarTasks()
            withAnimation(panelExpandAnimation) {
                viewModel.showSidebar = false
            }
            return
        }

        withAnimation(panelExpandAnimation) {
            if !viewModel.isExpanded {
                viewModel.chatState = .resolved
            }
            viewModel.showSidebar = true
        }
        sidebarLoadTask?.cancel()
        sidebarLoadTask = Task { @MainActor in
            guard !Task.isCancelled, presentation.isActive, viewModel.showSidebar else { return }
            viewModel.loadConversations(reset: true)
        }
    }

    private func handleScrollRequest(_ request: AIChatScrollRequest, proxy: ScrollViewProxy) {
        guard presentation.isActive, viewModel.shouldAutoScroll(for: request.reason) else {
            scrollRuntime.cancelPendingScroll()
            return
        }
        guard request.forcesVisible || scrollRuntime.isPinnedToBottom else { return }

        scrollRuntime.cancelPendingScroll()
        scrollRuntime.pendingScrollRequest = request

        let sequence = request.sequence
        scrollRuntime.pendingScrollTask = Task { @MainActor in
            defer {
                if scrollRuntime.pendingScrollRequest?.sequence == sequence {
                    scrollRuntime.pendingScrollRequest = nil
                    scrollRuntime.pendingScrollTask = nil
                }
            }
            let delay = scrollDelay(for: request.reason)
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled, presentation.isActive else { return }
            guard viewModel.shouldAutoScroll(for: request.reason) else {
                scrollRuntime.cancelPendingScroll()
                return
            }
            guard request.forcesVisible || scrollRuntime.isPinnedToBottom else { return }

            scrollRuntime.isPinnedToBottom = true
            performScrollToBottom(using: proxy, animated: request.animated)

            if request.reason == .toolPrompt {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, presentation.isActive else { return }
                guard viewModel.shouldAutoScroll(for: request.reason) else {
                    scrollRuntime.cancelPendingScroll()
                    return
                }
                scrollRuntime.isPinnedToBottom = true
                performScrollToBottom(using: proxy, animated: false)
            }
        }
    }

    private func performScrollToBottom(using proxy: ScrollViewProxy, animated: Bool) {
        let scroll = {
            proxy.scrollTo("bottom", anchor: .bottom)
        }

        if animated {
            withAnimation(.timingCurve(0.22, 0.84, 0.24, 1.0, duration: 0.24)) {
                scroll()
            }
        } else {
            scroll()
        }
    }

    private func isNearBottom(_ scrollView: NSScrollView) -> Bool {
        guard let documentView = scrollView.documentView else { return true }
        let remaining = documentView.frame.maxY - scrollView.contentView.bounds.maxY
        return remaining <= 36
    }

    private func updateScrollTracking(with scrollView: NSScrollView) {
        let nearBottom = isNearBottom(scrollView)

        if viewModel.isAutoScrollLockedForCurrentReply {
            scrollRuntime.cancelPendingScroll()
        }

        scrollRuntime.isPinnedToBottom = nearBottom
        if !nearBottom,
           viewModel.isAutoScrollLockedForCurrentReply || scrollRuntime.pendingScrollRequest?.forcesVisible != true {
            scrollRuntime.cancelPendingScroll()
        }
    }

    private func scrollDelay(for reason: AIChatScrollReason) -> UInt64 {
        switch reason {
        case .streaming:
            return 110_000_000
        case .toolStatus:
            return 90_000_000
        case .completion:
            return 60_000_000
        case .send:
            return 30_000_000
        case .conversationSwitch, .toolPrompt, .error:
            return 0
        }
    }
}

// Keep scroll requests from invalidating the transcript, composer, and sidebar.
private struct AIChatScrollRequestObserver: ViewModifier {
    @ObservedObject var requests: AIChatScrollRequests
    let onRequest: (AIChatScrollRequest) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: requests.latest) { _, request in onRequest(request) }
    }
}

private final class AIChatScrollRuntime {
    var isPinnedToBottom = true
    var pendingScrollTask: Task<Void, Never>?
    var pendingScrollRequest: AIChatScrollRequest?

    func cancelPendingScroll() {
        pendingScrollTask?.cancel()
        pendingScrollTask = nil
        pendingScrollRequest = nil
    }
}

private struct AIChatWindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        // Route the mouse-down explicitly. SwiftUI's hosting view does not
        // reliably forward implicit background dragging for this panel.
        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window, window.isMovable else { return }
            window.performDrag(with: event)
        }
    }
}

// MARK: - Top Bar Hover Button Style

private struct TopBarHoverButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(
                        configuration.isPressed ? 0.15 :
                        isHovered ? 0.08 : 0
                    ))
            )
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.15)) {
                    isHovered = hovering
                }
            }
    }
}

private struct AIChatScrollObserver: NSViewRepresentable {
    let onResolve: (NSScrollView) -> Void
    let onBoundsChange: (NSScrollView) -> Void
    let onUserScrollAwayFromBottom: (NSScrollView) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onResolve: onResolve,
            onBoundsChange: onBoundsChange,
            onUserScrollAwayFromBottom: onUserScrollAwayFromBottom
        )
    }

    func makeNSView(context: Context) -> FinderView {
        FinderView(coordinator: context.coordinator)
    }

    func updateNSView(_ nsView: FinderView, context: Context) {
        context.coordinator.onResolve = onResolve
        context.coordinator.onBoundsChange = onBoundsChange
        context.coordinator.onUserScrollAwayFromBottom = onUserScrollAwayFromBottom
        // Avoid locateNearbyScrollView() + full attach on every SwiftUI tick (e.g. streaming text).
        if let enc = nsView.enclosingScrollView, context.coordinator.attachedScrollView === enc {
            return
        }
        if nsView.enclosingScrollView == nil,
           let attached = context.coordinator.attachedScrollView,
           attached.window === nsView.window,
           nsView.isDescendant(of: attached) {
            return
        }
        nsView.resolveIfNeeded()
    }

    static func dismantleNSView(_ nsView: FinderView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        var onResolve: (NSScrollView) -> Void
        var onBoundsChange: (NSScrollView) -> Void
        var onUserScrollAwayFromBottom: (NSScrollView) -> Void
        /// Last scroll view passed to `attach`; used to skip redundant resolve during parent redraws.
        private(set) weak var attachedScrollView: NSScrollView?
        private weak var scrollView: NSScrollView?
        private var boundsObserver: NSObjectProtocol?
        private var liveScrollStartObserver: NSObjectProtocol?
        private var liveScrollObserver: NSObjectProtocol?
        private var liveScrollEndObserver: NSObjectProtocol?
        private var scrollWheelMonitor: Any?
        private var lastLiveScrollDistanceToBottom: CGFloat?

        init(
            onResolve: @escaping (NSScrollView) -> Void,
            onBoundsChange: @escaping (NSScrollView) -> Void,
            onUserScrollAwayFromBottom: @escaping (NSScrollView) -> Void
        ) {
            self.onResolve = onResolve
            self.onBoundsChange = onBoundsChange
            self.onUserScrollAwayFromBottom = onUserScrollAwayFromBottom
        }

        @MainActor
        deinit {
            detach()
        }

        func attach(to scrollView: NSScrollView) {
            guard self.scrollView !== scrollView else { return }
            detach()

            self.scrollView = scrollView
            self.attachedScrollView = scrollView
            scrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                MainActor.assumeIsolated {
                    guard let self, let scrollView else { return }
                    self.onBoundsChange(scrollView)
                }
            }
            liveScrollStartObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                MainActor.assumeIsolated {
                    guard let self, let scrollView else { return }
                    self.lastLiveScrollDistanceToBottom = Self.distanceToBottom(of: scrollView)
                }
            }
            liveScrollObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.didLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                MainActor.assumeIsolated {
                    guard let self, let scrollView else { return }
                    self.lockIfUserMovedAwayFromBottom(scrollView)
                }
            }
            liveScrollEndObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.lastLiveScrollDistanceToBottom = nil
                }
            }
            // Local monitor is required for trackpad deltas when `didLiveScroll` does not fire; scope is this
            // scroll view’s window + hit-testing to the scroll view bounds (not global).
            scrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self, weak scrollView] event in
                guard let self, let scrollView else { return event }
                guard event.window === scrollView.window else { return event }

                let locationInScrollView = scrollView.convert(event.locationInWindow, from: nil)
                guard scrollView.bounds.contains(locationInScrollView) else { return event }

                let distanceBeforeScroll = Self.distanceToBottom(of: scrollView)
                Task { @MainActor [weak self, weak scrollView] in
                    guard let self, let scrollView, self.attachedScrollView === scrollView else { return }
                    let distanceAfterScroll = Self.distanceToBottom(of: scrollView)
                    if distanceAfterScroll > distanceBeforeScroll + 0.5 {
                        self.onUserScrollAwayFromBottom(scrollView)
                    }
                }
                return event
            }

            onResolve(scrollView)
            onBoundsChange(scrollView)
        }

        private func lockIfUserMovedAwayFromBottom(_ scrollView: NSScrollView) {
            let currentDistanceToBottom = Self.distanceToBottom(of: scrollView)
            defer {
                lastLiveScrollDistanceToBottom = currentDistanceToBottom
            }

            guard let lastLiveScrollDistanceToBottom else { return }
            if currentDistanceToBottom > lastLiveScrollDistanceToBottom + 0.5 {
                onUserScrollAwayFromBottom(scrollView)
            }
        }

        private static func distanceToBottom(of scrollView: NSScrollView) -> CGFloat {
            guard let documentView = scrollView.documentView else { return 0 }
            return max(0, documentView.frame.maxY - scrollView.contentView.bounds.maxY)
        }

        func detach() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            if let liveScrollStartObserver {
                NotificationCenter.default.removeObserver(liveScrollStartObserver)
            }
            if let liveScrollObserver {
                NotificationCenter.default.removeObserver(liveScrollObserver)
            }
            if let liveScrollEndObserver {
                NotificationCenter.default.removeObserver(liveScrollEndObserver)
            }
            if let scrollWheelMonitor {
                NSEvent.removeMonitor(scrollWheelMonitor)
            }
            boundsObserver = nil
            liveScrollStartObserver = nil
            liveScrollObserver = nil
            liveScrollEndObserver = nil
            scrollWheelMonitor = nil
            lastLiveScrollDistanceToBottom = nil
            scrollView = nil
            attachedScrollView = nil
        }
    }

    final class FinderView: NSView {
        private weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init(frame: .zero)
            isHidden = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            return nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                coordinator?.detach()
            } else {
                resolveIfNeeded()
            }
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            resolveIfNeeded()
        }

        func resolveIfNeeded() {
            guard window != nil, let scrollView = enclosingScrollView ?? locateNearbyScrollView() else {
                return
            }
            coordinator?.attach(to: scrollView)
        }

        private func locateNearbyScrollView() -> NSScrollView? {
            var ancestor = superview
            while let view = ancestor {
                if let scrollView = view as? NSScrollView {
                    return scrollView
                }
                for sibling in view.subviews where sibling !== self {
                    if let scrollView = Self.firstScrollView(in: sibling) {
                        return scrollView
                    }
                }
                ancestor = view.superview
            }
            if let windowContentView = window?.contentView {
                return Self.firstScrollView(in: windowContentView)
            }
            return nil
        }

        private static func firstScrollView(in view: NSView) -> NSScrollView? {
            if let scrollView = view as? NSScrollView {
                return scrollView
            }
            for subview in view.subviews {
                if let scrollView = firstScrollView(in: subview) {
                    return scrollView
                }
            }
            return nil
        }
    }
}
