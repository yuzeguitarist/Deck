// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

/// Where messages are written: the text, the buttons around it and what goes with the message.
final class AIChatComposerView: NSView {
    let field = AIChatField()
    /// How things stand once nothing moves any more.
    private(set) var layoutOfText: AIChatComposerLayout
    /// Where the text begins. While the field grows or shrinks it is on its way to its place in the layout.
    var textOrigin: CGPoint {
        didSet { if textOrigin != oldValue { needsLayout = true } }
    }
    /// From the edges of this view to those of the plate, where text that is scrolled ends.
    var plateInset: CGFloat = 0 {
        didSet { if plateInset != oldValue { needsLayout = true } }
    }

    private let model: AIChatModel
    private let scrollView = NSScrollView()
    private let textClip = NSView()
    private let fade = CAGradientLayer()
    /// The buttons have a view of their own, always as high as the bar and at the bottom. Whatever
    /// comes above them, they do not move.
    private let buttons: AIChatHostingView<AIChatComposerButtons>
    private let extras: AIChatHostingView<AIChatComposerExtras>
    /// What the extras need, or needed while they fade away.
    private var extrasHeight: CGFloat = 0
    private var showsCaret = false
    /// Shows that what is held over the window can be let go.
    private let dropOutline = NSView()
    private var subscription: AnyCancellable?

    init(model: AIChatModel, accounts: AIAccountStore = .shared) {
        self.model = model
        layoutOfText = AIChatComposerLayout(
            width: AIChatPlacement.barWidth, modelWidth: 0, hasHistoryButton: false, hasAttachments: false, isEditing: false,
            fitsOnOneLine: { _ in true }, textHeight: { _ in 0 }
        )
        textOrigin = layoutOfText.text.origin
        buttons = AIChatHostingView(rootView: AIChatComposerButtons(model: model, modelWidth: 0, accounts: accounts))
        extras = AIChatHostingView(rootView: AIChatComposerExtras(model: model, accounts: accounts))
        super.init(frame: .zero)
        dropOutline.wantsLayer = true
        dropOutline.layer?.cornerRadius = AIChatMetrics.fieldRadius
        dropOutline.layer?.cornerCurve = .continuous
        dropOutline.layer?.borderWidth = 1.5
        dropOutline.isHidden = true

        scrollView.contentView = AIChatFieldClipView()
        scrollView.drawsBackground = false
        scrollView.verticalScroller = AIChatScrollBar(isHorizontal: false)
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = field
        textClip.wantsLayer = true
        textClip.layer?.mask = fade
        textClip.addSubview(scrollView)
        fade.startPoint = CGPoint(x: 0.5, y: 1)
        fade.endPoint = CGPoint(x: 0.5, y: 0)
        fade.colors = [0, 1, 1, 0].map { CGColor(gray: 0, alpha: $0) }
        for view in [dropOutline, buttons, extras, textClip] { addSubview(view) }

        model.field = field
        field.onChange = { [weak self] in self?.textChanged() }
        field.onSubmit = { [weak model] in model?.submit() }
        field.onRecall = { [weak model] in model?.editLast() }
        field.onEscape = { [weak model] in model?.escape() }
        field.onPaste = { [weak model] in model?.take(from: $0) ?? false }
        field.onPage = { [weak model] in model?.scroller?.page($0) }
        // The button for the model is as wide as its name.
        subscription = accounts.objectWillChange.receive(on: DispatchQueue.main).sink { [weak model] in model?.onLayoutChange?() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override var isFlipped: Bool { true }

    private func textChanged() {
        showsCaret = true
        model.textChanged()
    }

    /// Works out where things go in `width`, and how high that is.
    func prepare(width: CGFloat, accounts: AIAccountStore = .shared) -> CGFloat {
        field.placeholder = if model.isDropTarget {
            NSLocalizedString("松开即可添加", comment: "AI chat: placeholder while something is dragged over the window")
        } else if model.thread.isEmpty {
            NSLocalizedString("有问题，尽管问", comment: "AI chat: placeholder of the message field in a new chat")
        } else {
            NSLocalizedString("继续问", comment: "AI chat: placeholder of the message field in a chat that has begun")
        }
        dropOutline.isHidden = !model.isDropTarget
        let layout = AIChatComposerLayout(
            width: width,
            modelWidth: AIChatModelButton.width(accounts, limit: min(240, width * 0.36)),
            hasHistoryButton: model.offersHistory,
            hasAttachments: !model.attachments.isEmpty,
            isEditing: model.edited != nil,
            fitsOnOneLine: field.fitsOnOneLine(of:),
            textHeight: field.height(in:)
        )
        if layout.modelWidth != layoutOfText.modelWidth {
            buttons.rootView = AIChatComposerButtons(model: model, modelWidth: layout.modelWidth, accounts: accounts)
        }
        layoutOfText = layout
        needsLayout = true
        return layout.height
    }

    override func layout() {
        super.layout()
        buttons.frame = CGRect(x: 0, y: bounds.height - AIChatMetrics.barHeight, width: bounds.width, height: AIChatMetrics.barHeight)
        dropOutline.frame = bounds.insetBy(dx: AIChatMetrics.fieldInset, dy: AIChatMetrics.fieldInset)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dropOutline.layer?.borderColor = NSColor(AIChatColors.secondary).cgColor
        }
        layoutExtras()
        layoutField()
    }

    /// How much of their room the extras have: 1 when they stand above the text, 0 without them, and
    /// what is between while the field grows or shrinks.
    private var extrasShare: CGFloat {
        guard extrasHeight > 0 else { return 0 }
        let top = AIChatComposerLayout.topInset
        return min(max((textOrigin.y - top) / (extrasHeight + AIChatComposerLayout.gap - top), 0), 1)
    }

    /// They come and go with their room, and are not seen while the text is still in it.
    private func layoutExtras() {
        if layoutOfText.extrasHeight > 0 { extrasHeight = layoutOfText.extrasHeight }
        // On their way out they are gone before the text comes; on their way in the text has to be gone.
        let start = layoutOfText.extrasHeight > 0 ? 0.75 : 0.6
        extras.alphaValue = min(max((extrasShare - start) / (1 - start), 0), 1)
        extras.isHidden = extras.alphaValue == 0
        extras.frame = CGRect(x: 0, y: 0, width: bounds.width, height: extrasHeight)
    }

    /// The text can be scrolled up to the edge of the plate, or of what stands above it, and runs out
    /// below its last line.
    private func layoutField() {
        let layout = layoutOfText
        let gap = AIChatComposerLayout.gap
        // 1 between the buttons, 0 in the rows above them.
        let (line, column) = (AIChatComposerLayout.lineInset, AIChatComposerLayout.textInset)
        let between = min(max((textOrigin.x - column) / (line - column), 0), 1)
        func mix(_ rows: CGFloat, _ line: CGFloat, _ share: CGFloat? = nil) -> CGFloat { rows + (line - rows) * (share ?? between) }

        let room = AIChatField.caretRoom
        // The room above the text gets its size bit by bit, too: what was scrolled away stays out of sight.
        let (free, share) = (AIChatComposerLayout.topInset - plateInset, extrasShare)
        let top = max(plateInset, (textOrigin.y - free - (gap - free) * share).rounded())
        let bottom = bounds.height - mix(AIChatMetrics.buttonInset + AIChatMetrics.buttonSize, (AIChatMetrics.barHeight - AIChatField.line) / 2)
        // Not over the buttons while the text is still beside them.
        let right = mix(bounds.width - plateInset, line + layout.lineWidth + room, min(between * 2, 1))
        let frame = CGRect(x: textOrigin.x - room, y: top, width: right - textOrigin.x + room, height: max(0, bottom - top))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textClip.frame = frame
        scrollView.frame = textClip.bounds
        field.setColumn(layout.text.width)
        field.textTop = textOrigin.y - top
        field.textBottom = mix(gap, 0)
        field.frame = CGRect(x: 0, y: 0, width: frame.width, height: max(frame.height, field.textTop + layout.textHeight + field.textBottom))
        (scrollView.contentView as? AIChatFieldClipView)?.isLocked = !layout.isScrolling
        scrollView.hasVerticalScroller = layout.isScrolling
        // Beside the round corner there is no room for it.
        scrollView.scrollerInsets = NSEdgeInsets(top: 16 - 14 * share, left: 0, bottom: gap, right: 0)
        fade.frame = textClip.bounds
        if frame.height > 0 {
            fade.locations = [0, min(gap / frame.height, 0.5) as NSNumber, 1 - min(field.textBottom / frame.height, 0.5) as NSNumber, 1]
        }
        CATransaction.commit()
        if showsCaret {
            field.scrollRangeToVisible(field.selectedRange())
            showsCaret = bounds.height != layout.height
        }
    }
}

/// Does not move while all of the text has its place: what is behind is only the field, which still grows.
private final class AIChatFieldClipView: NSClipView {
    var isLocked = true {
        didSet { if isLocked, bounds.origin != .zero { scroll(to: .zero) } }
    }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        isLocked ? NSRect(origin: .zero, size: proposedBounds.size) : super.constrainBoundsRect(proposedBounds)
    }
}
