// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// The preview of the row under the pointer, beside the Paste Stack.
///
/// The keyboard stays with the app in front, into which ⌘V pastes the next item. So everything here follows the pointer.
final class PasteStackPreview: NSObject, PreviewOwner {
    /// The window of the stack and what is seen of it on the screen, while the stack is open.
    private let stack: () -> (window: NSWindow, frame: CGRect)?
    private lazy var controller = PreviewWindowController(owner: self)
    private var hover = HoverPreview<UUID>()
    private var settling: DispatchWorkItem?
    /// The entry whose content is made ready while the pointer rests, so that showing it does not hold up the app.
    private var preparation: (id: UUID, isDone: Bool, task: Task<Void, Never>)?
    private var trackingArea: NSTrackingArea?
    /// What a preview was made ready for and is in no history.
    private var remembered: [UUID: ClipboardItem] = [:]
    private var changeCountBeforeMenu = 0

    var entries: [PasteStackEntry<ClipboardItem>] = [] {
        didSet {
            hover.keep(entries.map(\.id), at: now)
            if let preparation, !entries.contains(where: { $0.id == preparation.id }) {
                preparation.task.cancel()
                self.preparation = nil
            }
            update()
            for (id, item) in remembered where !entries.contains(where: { $0.id == id }) {
                remembered[id] = nil
                forget(item)
            }
        }
    }

    init(stack: @escaping () -> (window: NSWindow, frame: CGRect)?) {
        self.stack = stack
        super.init()
        let menus = NotificationCenter.default
        menus.addObserver(self, selector: #selector(menuOpened), name: NSMenu.didBeginTrackingNotification, object: nil)
        menus.addObserver(self, selector: #selector(menuClosed), name: NSMenu.didEndTrackingNotification, object: nil)
        menus.addObserver(self, selector: #selector(menuActs), name: NSMenu.willSendActionNotification, object: nil)
        menus.addObserver(self, selector: #selector(menuHasActed), name: NSMenu.didSendActionNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            workspace.addObserver(self, selector: #selector(close), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(close), name: .init("com.apple.screenIsLocked"), object: nil)
    }

    /// What the preview shows.
    var item: ClipboardItem? { controller.window?.isVisible == true ? controller.item : nil }

    // MARK: - Pointer

    /// The pointer is on a row, at a point on the screen.
    func pointerMoved(to point: CGPoint, overRow row: UUID) {
        hover.move(to: point, over: .row(row), preview: visibleFrame, at: now)
        update()
    }

    func pointerLeft(row: UUID) {
        hover.leave(.row(row), at: now)
        update()
    }

    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { pointerMoved(inPreview: event) }

    @objc(mouseMoved:) func mouseMoved(with event: NSEvent) { pointerMoved(inPreview: event) }

    @objc(mouseExited:) func mouseExited(with event: NSEvent) {
        hover.leave(.preview, at: now)
        update()
    }

    private func pointerMoved(inPreview event: NSEvent) {
        guard let window = controller.window else { return }
        hover.move(to: window.convertPoint(toScreen: event.locationInWindow), over: .preview, preview: visibleFrame, at: now)
        update()
    }

    /// Opens or closes the preview of a row without the pointer.
    func toggle(_ row: UUID) {
        if hover.shown == row { hover.close() } else { hover.open(row) }
        update()
    }

    @objc func close() {
        hover.close()
        update()
    }

    @objc private func menuOpened() {
        hover.hold(true, at: now)
        update()
    }

    @objc private func menuClosed() {
        hover.hold(false, at: now)
        update()
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: - Window

    private func update() {
        settling?.cancel()
        settling = hover.deadline.map { deadline in
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.hover.settle(at: deadline)
                self.update()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now), execute: work)
            return work
        }
        let stack = stack()
        if let stack, let next = entries.first(where: { $0.id == hover.next }) { prepare(next, beside: stack.window) }
        guard let stack, let entry = entries.first(where: { $0.id == hover.shown }) else {
            if controller.window?.isVisible == true { controller.hide() }
            return
        }
        // Until its content is ready the preview before it stays. Once it is open it does not move, also when the stack grows.
        guard let preparation, preparation.id == entry.id, preparation.isDone, item !== entry.payload else { return }
        controller.show(item: entry.payload, relativeTo: stack.window)
        track(beside: stack.frame)
    }

    private func prepare(_ entry: PasteStackEntry<ClipboardItem>, beside window: NSWindow) {
        guard preparation?.id != entry.id else { return }
        preparation?.task.cancel()
        if entry.isEphemeral { remembered[entry.id] = entry.payload }
        preparation = (entry.id, false, Task { [weak self, controller] in
            await controller.prepare(entry.payload, relativeTo: window)
            guard !Task.isCancelled, let self else { return }
            self.preparation?.isDone = true
            self.update()
        })
    }

    /// What is seen of the preview on the screen.
    private var visibleFrame: CGRect? {
        controller.window.flatMap { $0.isVisible ? $0.frame.insetBy(dx: Self.inset, dy: Self.inset) : nil }
    }

    private static let inset = PreviewChromeMetrics.outerPadding / 2

    /// The pointer is in the preview from the edge of the stack on, so that nothing lies between the two.
    private func track(beside stack: CGRect) {
        guard let window = controller.window, let content = window.contentView else { return }
        let (_, zone) = window.frame.midX > stack.midX
            ? window.frame.divided(atDistance: stack.maxX - window.frame.minX, from: .minXEdge)
            : window.frame.divided(atDistance: window.frame.maxX - stack.minX, from: .maxXEdge)
        let rect = content.convert(window.convertFromScreen(zone), from: nil)
        guard trackingArea?.rect != rect || trackingArea.map(content.trackingAreas.contains) != true else { return }
        if let trackingArea { content.removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self)
        content.addTrackingArea(area)
        trackingArea = area
    }

    func configureWindowSharing() {
        controller.configureWindowSharing()
    }

    func releaseWindow() {
        trackingArea = nil
        controller.releaseResources()
    }

    // MARK: - Owner

    var hasKeyboard: Bool { false }

    func previewFrame(for size: CGSize, beside window: NSWindow) -> CGRect {
        let size = CGSize(width: size.width - Self.inset * 2, height: size.height - Self.inset * 2)
        return PreviewPlacement.frame(for: size, beside: stack()?.frame ?? window.frame, on: NSScreen.screens.map(\.visibleFrame))
            .insetBy(dx: -Self.inset, dy: -Self.inset)
    }

    func copyOrigin(of item: ClipboardItem) -> ClipboardService.CopyOrigin {
        .pasteStack(isEphemeral: entries.first { $0.payload === item }?.isEphemeral == true)
    }

    func openElsewhere(_ open: @escaping () -> Void) { open() }

    func showQRCode(of url: URL) {
        QRCodeWindowController.shared.show(url: url, relativeTo: controller.window, takesKeyboard: false)
    }

    // MARK: - Content in no history

    @objc private func menuActs() {
        changeCountBeforeMenu = ClipboardService.shared.pasteboard.changeCount
    }

    /// Selected text is copied by the system's own menu, as another app would copy it. Out of an item that is in no history it
    /// takes the same way as what the buttons of the preview copy.
    @objc private func menuHasActed() {
        let pasteboard = ClipboardService.shared.pasteboard
        guard pasteboard.changeCount != changeCountBeforeMenu, let item, remembered.values.contains(where: { $0 === item }),
              pasteboard.types?.contains(ClipboardService.shared.deckPasteboardType) != true,
              let text = pasteboard.string(forType: .string) else { return }
        ClipboardService.shared.copyPlainTextFromDeck(text, sourceItem: item, from: copyOrigin(of: item))
    }

    /// Takes out of the memory what a preview keeps to be there at once the next time.
    private func forget(_ item: ClipboardItem) {
        ClipboardImagePreviewCache.removeAll()
        MarkdownPreviewCache.removeAll()
        item.url.map(LinkMetadataService.shared.forget)
        Task { await SmartContentCache.shared.invalidate(id: item.uniqueId) }
    }
}
