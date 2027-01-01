// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Everything in the window. The message field stands at the bottom and stays where it is while the
/// conversation grows above it and the history beside it. Both appear once there is room for them, so
/// no text is ever cut by an edge that moves.
final class AIChatPanelView: NSView, AIChatHandle {
    private let model: AIChatModel
    private let sizes = AIChatLayout()
    private let history: AIChatHostingView<AIChatHistoryView>
    private let historyPlate = AIChatPlateView()
    private let transcript: AIChatHostingView<AIChatTranscriptView>
    private let transcriptClip = NSView()
    private let fade = CAGradientLayer()
    private let header: AIChatHostingView<AIChatHeaderView>
    private let approval: AIChatHostingView<AIChatApprovalView>
    /// Says how high a question will be.
    private let approvalRuler: NSHostingController<AIChatApprovalView>
    private let plate = AIChatPlateView()
    let composer: AIChatComposerView
    let edges = AIChatEdgesView()

    /// The size of the conversation once the window has stopped moving.
    private var conversation = CGSize(width: AIChatPlacement.barWidth, height: 0)
    /// The middle of the conversation and of its message field.
    var middle = AIChatPlacement.barWidth / 2 {
        didSet { if middle != oldValue { needsLayout = true } }
    }
    /// The height of the message field, which follows `composerHeight` when that changes.
    var fieldHeight = AIChatMetrics.barHeight {
        didSet { if fieldHeight != oldValue { needsLayout = true } }
    }
    private var composerHeight = AIChatMetrics.barHeight
    private var approvalHeight: CGFloat = 0
    private var isPassingScroll = false

    init(model: AIChatModel) {
        self.model = model
        history = AIChatHostingView(rootView: AIChatHistoryView(model: model))
        transcript = AIChatHostingView(rootView: AIChatTranscriptView(model: model, layout: sizes))
        header = AIChatHostingView(rootView: AIChatHeaderView(model: model))
        let question = AIChatApprovalView(approvals: [], lineHeightLimit: 0) { _, _ in }
        approval = AIChatHostingView(rootView: question)
        approvalRuler = NSHostingController(rootView: question)
        composer = AIChatComposerView(model: model)
        super.init(frame: CGRect(x: 0, y: 0, width: AIChatPlacement.barWidth, height: AIChatMetrics.barHeight))
        wantsLayer = true

        transcriptClip.wantsLayer = true
        transcriptClip.layer?.mask = fade
        transcriptClip.addSubview(transcript)
        fade.startPoint = CGPoint(x: 0.5, y: 1)
        fade.endPoint = CGPoint(x: 0.5, y: 0)
        fade.colors = [0, 0, 1, 1, 0, 0].map { CGColor(gray: 0, alpha: $0) }
        for view in [transcriptClip, historyPlate, history, header, plate, approval, composer, edges] { addSubview(view) }
        registerForDraggedTypes([.fileURL, .string, .png, .tiff])
        followFingers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    // MARK: - Layout

    /// The height of the message field in a conversation, or a bar, of `width`.
    func prepareComposer(in width: CGFloat) -> CGFloat {
        composerHeight = composer.prepare(width: min(width, AIChatPlacement.barWidth))
        needsLayout = true
        return composerHeight
    }

    /// Makes the conversation ready for the size it will have.
    func prepareConversation(_ size: CGSize) {
        conversation = size
        prepareApproval()
        let inset = composerHeight + (approvalHeight > 0 ? approvalHeight + AIChatMetrics.fieldInset : 0)
        if inset != sizes.bottomInset { sizes.bottomInset = inset }
        needsLayout = true
    }

    private func prepareApproval() {
        let thread = model.thread
        guard !thread.approvals.isEmpty || approvalHeight > 0 else { return }
        // There is always a piece of the conversation left above the question.
        let limit = max(60, conversation.height - composerHeight - AIChatMetrics.headerHeight - 190)
        let width = min(conversation.width, AIChatPlacement.barWidth) - AIChatMetrics.fieldInset * 2
        let question = AIChatApprovalView(approvals: thread.approvals, lineHeightLimit: limit) { [weak thread] in thread?.respond($0, to: $1) }
        approval.rootView = question
        approvalRuler.rootView = question
        let isNew = approvalHeight == 0
        approvalHeight = thread.approvals.isEmpty ? 0 : ceil(approvalRuler.sizeThatFits(in: CGSize(width: width, height: 10_000)).height)
        if isNew, approvalHeight > 0 { raiseApproval() }
    }

    /// Brings a question up from the message field.
    private func raiseApproval() {
        guard !AIChatMotion.isReduced, let layer = approval.layer else { return }
        let rise = CASpringAnimation(perceptualDuration: 0.32, bounce: 0.1)
        rise.keyPath = "transform.translation.y"
        // Downwards is the other way around in a layer that counts from the top.
        rise.fromValue = layer.superlayer?.contentsAreFlipped() == true ? 14 : -14
        rise.toValue = 0
        rise.duration = rise.settlingDuration
        layer.add(rise, forKey: "rise")
        let light = CABasicAnimation(keyPath: "opacity")
        light.fromValue = 0
        light.duration = 0.16
        layer.add(light, forKey: "light")
    }

    override func layout() {
        super.layout()
        let area = CGRect(x: middle - conversation.width / 2, y: bounds.height - conversation.height, width: conversation.width, height: conversation.height)
        let growth = conversation.height > fieldHeight ? (bounds.height - fieldHeight) / (conversation.height - fieldHeight) : 0
        /// From 0 to 1 while the window grows through a part of its height.
        func shown(from start: CGFloat, to end: CGFloat) -> CGFloat { min(max((growth - start) / (end - start), 0), 1) }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let composerWidth = min(conversation.width, AIChatPlacement.barWidth)
        composer.frame = CGRect(x: middle - composerWidth / 2, y: 0, width: composerWidth, height: fieldHeight)
        // On its own the message field is the window.
        composer.plateInset = growth > 0 ? AIChatMetrics.fieldInset : 0
        plate.frame = composer.frame.insetBy(dx: AIChatMetrics.fieldInset, dy: AIChatMetrics.fieldInset)
        plate.alphaValue = shown(from: 0, to: 0.3)
        approval.isHidden = approvalHeight == 0
        approval.frame = CGRect(
            x: composer.frame.minX + AIChatMetrics.fieldInset, y: fieldHeight, width: composer.frame.width - AIChatMetrics.fieldInset * 2, height: approvalHeight
        )

        // It keeps to the edges of the window and is gone before they come close to the message field.
        let (left, right) = (max(area.minX, 0), min(area.maxX, bounds.width))
        header.frame = CGRect(x: left, y: bounds.height - AIChatMetrics.headerHeight, width: right - left, height: AIChatMetrics.headerHeight)
        show(header, shown(from: 0.45, to: 0.9))
        // It rises with the upper edge from below the message field.
        transcriptClip.frame = area.intersection(bounds)
        transcript.frame = CGRect(x: area.minX - transcriptClip.frame.minX, y: transcriptClip.frame.height - area.height, width: area.width, height: area.height)
        layoutFade(in: transcriptClip.frame.size)
        show(transcriptClip, shown(from: 0.25, to: 0.8))

        layoutHistory(beside: area, shown: shown(from: 0.45, to: 0.9))
        edges.frame = bounds
        CATransaction.commit()
    }

    private func show(_ view: NSView, _ alpha: CGFloat) {
        view.alphaValue = alpha
        view.isHidden = alpha == 0
    }

    /// The plate opens with the window. Its lines are always as wide as it is and appear when there is
    /// room for them, so nothing is cut off by an edge that moves.
    private func layoutHistory(beside area: CGRect, shown: CGFloat) {
        let inset = AIChatMetrics.fieldInset
        let opening = min(max(area.minX / AIChatPlacement.historyWidth, 0), 1)
        historyPlate.frame = CGRect(x: inset, y: inset, width: max(0, area.minX - inset), height: bounds.height - inset * 2)
        historyPlate.layer?.cornerRadius = min(AIChatMetrics.fieldRadius, historyPlate.frame.width / 2)
        show(historyPlate, min(opening * 4, 1) * shown)
        let room = 0.7
        let height = max(conversation.height, bounds.height)
        history.frame = CGRect(x: 0, y: bounds.height - height, width: AIChatPlacement.historyWidth * max(opening, room), height: height)
        show(history, min(max((opening - room) / (0.96 - room), 0), 1) * shown)
    }

    /// Lets the conversation run out under the header and above the message field.
    private func layoutFade(in size: CGSize) {
        guard size.height > 0 else { return }
        fade.frame = CGRect(origin: .zero, size: size)
        let top = AIChatMetrics.headerHeight
        let end = size.height - sizes.bottomInset + composerHeight - fieldHeight + 4
        fade.locations = [0, top - 14, top + 2, end - 20, end, size.height].map { NSNumber(value: min(max($0 / size.height, 0), 1)) }
    }

    // MARK: - Fingers

    private var taps: TouchMonitor?
    private var drag: TouchDrag?
    /// The edges that a finger took hold of, or nil where it moves the window.
    private var heldEdges: AIChatPlacement.Edges?

    private func followFingers() {
        taps = TouchMonitor.taps(on: self) { [weak self] in (self?.window as? AIChatPanel)?.press(at: $0) }
        drag = TouchDrag(
            on: self,
            from: { [weak self] in self?.takesFinger(at: $0) ?? false },
            towards: { [weak self] in self?.isMeant($0) ?? false },
            // A handle moves the window also after a finger has rested on it. On a text that opens a menu.
            before: { $0 is NSPanGestureRecognizer || $0.view is AIChatHandle && !($0.view is NSText) }
        ) { [weak self] phase in
            guard let self else { return }
            guard let edges = heldEdges else { return (window as? AIChatPanel)?.drag(phase) ?? () }
            switch phase {
            case .began: break
            case .moved(let distance): self.edges.onPull?(edges, distance)
            case .ended, .cancelled: self.edges.onPull?(edges, nil)
            }
        }
    }

    private func takesFinger(at place: NSPoint) -> Bool {
        heldEdges = edges.edgesForFinger(at: edges.convert(place, from: nil))
        let view = hitTest(superview?.convert(place, from: nil) ?? place)
        return heldEdges != nil || (view as? AIChatHandle)?.movesWindow == true
    }

    /// An edge is pulled across. Along it the finger scrolls.
    private func isMeant(_ distance: CGSize) -> Bool {
        switch heldEdges {
        case .left, .right: abs(distance.width) > abs(distance.height)
        case .top, .bottom: abs(distance.height) > abs(distance.width)
        default: true
        }
    }

    // MARK: - Pointer

    var movesWindow: Bool { (window as? AIChatPanel)?.isBar == true }

    /// Reaches here from what is neither a control nor text.
    override func mouseDown(with event: NSEvent) {
        (window as? AIChatPanel)?.press(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Over the header and the message field, scrolling is meant for the conversation.
    override func scrollWheel(with event: NSEvent) {
        // What the conversation has no use for comes back here.
        guard !isPassingScroll else { return }
        isPassingScroll = true
        model.scroller?.scrollView?.scrollWheel(with: event)
        isPassingScroll = false
    }

    // MARK: - Dropping

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        model.isDropTarget = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        model.isDropTarget = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        model.isDropTarget = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        if !model.take(from: pasteboard), let text = pasteboard.string(forType: .string) {
            composer.field.insertText(text, replacementRange: composer.field.selectedRange())
        }
        model.focusField()
        return true
    }
}
