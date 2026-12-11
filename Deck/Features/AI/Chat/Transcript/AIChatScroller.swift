// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation
import SwiftUI

/// Keeps the end of a conversation in sight while it grows, until the person scrolls away from it.
@Observable
final class AIChatScroller {
    /// Whether the end is so far away that a way back is offered.
    private(set) var isAway = false
    /// Told when the top comes near, to show what is above it.
    @ObservationIgnored var onNearTop: (() -> Void)?

    @ObservationIgnored private(set) weak var scrollView: NSScrollView?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var timer: AIChatFrameTimer?
    @ObservationIgnored private var isFollowing = true
    @ObservationIgnored private var isPersonScrolling = false {
        didSet { if isPersonScrolling != oldValue { showBar() } }
    }
    @ObservationIgnored private var hidingBar: Task<Void, Never>?
    @ObservationIgnored private var isAddingAbove = false
    /// Set while a disclosure animates. The scroll offset is not adjusted meanwhile.
    @ObservationIgnored private var isHeld = false
    /// Content changes before this time jump to the end without animation, because layout is still settling.
    @ObservationIgnored private var settles = ContinuousClock.now
    @ObservationIgnored private var contentHeight: CGFloat = 0
    @ObservationIgnored private var offset: CGFloat = 0

    func attach(to scrollView: NSScrollView) {
        guard scrollView !== self.scrollView, let content = scrollView.documentView else { return }
        detach()
        self.scrollView = scrollView
        // A bar that is always there would stand in the middle of the window, and one for every line
        // that is written would flicker.
        scrollView.verticalScroller = AIChatScrollBar(isHorizontal: false)
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScroller?.alphaValue = 0
        content.postsFrameChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        observe(NSView.frameDidChangeNotification, of: content) { $0.contentChanged() }
        observe(NSView.frameDidChangeNotification, of: scrollView.contentView) { $0.contentChanged() }
        observe(NSView.boundsDidChangeNotification, of: scrollView.contentView) { $0.moved() }
        observe(NSScrollView.willStartLiveScrollNotification, of: scrollView) { $0.isPersonScrolling = true }
        observe(NSScrollView.didLiveScrollNotification, of: scrollView) { $0.personScrolled() }
        observe(NSScrollView.didEndLiveScrollNotification, of: scrollView) {
            $0.isPersonScrolling = false
            if $0.isFollowing { $0.follow() }
        }
        contentHeight = content.frame.height
        settles = .now + .milliseconds(400)
        if isFollowing { jump(to: end) }
    }

    func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        timer?.stop()
        timer = nil
        scrollView = nil
    }

    private func observe(_ name: Notification.Name, of object: AnyObject, _ action: @escaping @MainActor (AIChatScroller) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        })
    }

    /// The offset at which the end is at the bottom.
    private var end: CGFloat {
        guard let scrollView, let content = scrollView.documentView else { return 0 }
        return max(0, content.frame.height - scrollView.contentView.bounds.height)
    }

    // MARK: - Following

    private func contentChanged() {
        let height = scrollView?.documentView?.frame.height ?? 0
        let added = height - contentHeight
        contentHeight = height
        if isAddingAbove, added > 0 {
            // What was in sight stays there.
            isAddingAbove = false
            jump(to: offset + added)
        } else if isHeld {
            if offset > end { jump(to: end) }
        } else if isFollowing {
            follow()
        }
        updateAway()
    }

    private func follow() {
        guard !isPersonScrolling, let scrollView else { return }
        let distance = end - scrollView.contentView.bounds.minY
        guard abs(distance) >= 0.5 else { return }
        // Only what is written glides in; a conversation that is opened is there at once.
        if AIChatMotion.isReduced || ContinuousClock.now < settles || distance < 0 || distance > scrollView.contentView.bounds.height * 0.8 {
            jump(to: end)
        } else if timer == nil {
            timer = AIChatFrameTimer(in: scrollView) { [weak self] elapsed in self?.glide(elapsed) ?? false }
        }
    }

    private func glide(_ elapsed: TimeInterval) -> Bool {
        guard isFollowing, !isPersonScrolling else {
            timer = nil
            return false
        }
        let remaining = end - offset
        guard remaining > 0.5 else {
            timer = nil
            jump(to: end)
            return false
        }
        move(to: offset + max(0.5, remaining * (1 - exp(-elapsed * 13))))
        return true
    }

    private func jump(to offset: CGFloat) {
        timer?.stop()
        timer = nil
        move(to: offset)
    }

    private func move(to new: CGFloat) {
        guard let scrollView else { return }
        offset = min(max(0, new), end)
        let scale = scrollView.window?.backingScaleFactor ?? 2
        let targetY = (offset * scale).rounded() / scale
        guard abs(targetY - scrollView.contentView.bounds.minY) >= 0.25 else { return }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: - The person

    /// The scroll bar is for the person, who sees it while scrolling and a little longer.
    private func showBar() {
        hidingBar?.cancel()
        if isPersonScrolling { scrollView?.verticalScroller?.alphaValue = 1 }
        guard !isPersonScrolling else { return }
        hidingBar = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.scrollView?.verticalScroller?.alphaValue = 0 }
        }
    }

    private func moved() {
        guard let scrollView else { return }
        if timer == nil { offset = scrollView.contentView.bounds.minY }
        if offset < 500, contentHeight > scrollView.contentView.bounds.height { onNearTop?() }
        updateAway()
    }

    private func personScrolled() {
        guard let scrollView else { return }
        let position = scrollView.contentView.bounds.minY
        timer?.stop()
        timer = nil
        isFollowing = end - position < 12
        offset = position
        updateAway()
    }

    private func updateAway() {
        guard !isHeld, let scrollView else { return }
        let isAway = !isFollowing && end - scrollView.contentView.bounds.minY > 60
        if isAway != self.isAway { self.isAway = isAway }
    }

    /// Freezes the scroll offset while a disclosure animates, so the clicked line stays under the pointer.
    func hold() {
        timer?.stop()
        timer = nil
        isHeld = true
    }

    /// Ends `hold()`. Following resumes when the end is still visible.
    func release() {
        isHeld = false
        isFollowing = end - offset < 12
        updateAway()
    }

    /// Scrolls an opening disclosure out from under the message field, at most until its first line reaches the top.
    func show(from top: CGFloat, to bottom: CGFloat, above inset: CGFloat) {
        guard isHeld, let scrollView else { return }
        let hidden = bottom - (scrollView.contentView.bounds.height - inset)
        let room = top - AIChatMetrics.headerHeight - 8
        if min(hidden, room) > 0 { jump(to: offset + min(hidden, room)) }
    }

    /// More is about to be shown above what is there.
    func willAddAbove() {
        isAddingAbove = true
    }

    func scrollToEnd() {
        isFollowing = true
        settles = .now
        guard let scrollView else { return }
        offset = scrollView.contentView.bounds.minY
        follow()
        updateAway()
    }

    /// Moves by most of what is in sight, for the keyboard.
    func page(_ direction: CGFloat) {
        guard let scrollView else { return }
        let step = max(40, scrollView.contentView.bounds.height - AIChatMetrics.headerHeight - 120)
        jump(to: scrollView.contentView.bounds.minY + direction * step)
        isFollowing = end - offset < 12
        updateAway()
    }
}

/// Finds the scroll view around the conversation.
struct AIChatScrollerAttachment: NSViewRepresentable {
    let scroller: AIChatScroller

    func makeNSView(context: Context) -> NSView {
        let view = Probe()
        view.scroller = scroller
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        var scroller: AIChatScroller?

        override func viewWillMove(toWindow window: NSWindow?) {
            super.viewWillMove(toWindow: window)
            if window == nil { scroller?.detach() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, let enclosingScrollView { scroller?.attach(to: enclosingScrollView) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
