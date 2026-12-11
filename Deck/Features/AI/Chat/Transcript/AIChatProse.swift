// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Paragraphs, lists and headings with no code or table between them, set and selected as one text.
/// While an answer is written it hands new text straight to its view, past SwiftUI.
final class AIChatProse {
    private var pieces: [NSAttributedString] = []
    private weak var view: AIChatProseTextView?

    init(_ pieces: [NSAttributedString] = []) {
        self.pieces = pieces
    }

    /// Replaces everything after the first `kept` pieces.
    func replace(after kept: Int, with new: [NSAttributedString]) {
        let kept = min(kept, pieces.count)
        pieces.replaceSubrange(kept..., with: new)
        guard let view else { return }
        // A line break stands between two pieces.
        let start = pieces[..<kept].reduce(max(0, kept - 1)) { $0 + $1.length }
        view.replaceProseText(from: start, with: Self.joined(pieces[kept...], after: kept > 0 ? pieces[kept - 1] : nil))
    }

    var text: NSAttributedString { Self.joined(pieces[...]) }

    fileprivate func show(in view: AIChatProseTextView) {
        self.view = view
        view.prose = self
        view.replaceText(from: 0, with: text)
    }

    private static func joined(_ pieces: ArraySlice<NSAttributedString>, after previous: NSAttributedString? = nil) -> NSAttributedString {
        let output = NSMutableAttributedString()
        var last = previous
        for piece in pieces {
            if let last {
                // The line break belongs to the paragraph it ends.
                let attributes = last.length > 0 ? last.attributes(at: last.length - 1, effectiveRange: nil) : [:]
                output.append(NSAttributedString(string: "\n", attributes: attributes.filter { $0.key != .backgroundColor && $0.key != .link && $0.key != .kern }))
            }
            output.append(piece)
            last = piece
        }
        return output
    }
}

final class AIChatProseTextView: AIChatTextView {
    fileprivate var prose: AIChatProse?
    private var isSettingColumn = false
    private var cachedFitWidth: CGFloat = -1
    private var cachedFitVersion: UInt64 = .max
    private var cachedFitLineLimit: Int = -1
    private var cachedFitSize: CGSize = .zero
    /// Lines shown at most; 0 shows all.
    var lineLimit = 0 {
        didSet {
            guard lineLimit != oldValue else { return }
            cachedFitLineLimit = -1
            textContainer?.maximumNumberOfLines = lineLimit
            textContainer?.lineBreakMode = lineLimit > 0 ? .byTruncatingTail : .byWordWrapping
            invalidateIntrinsicContentSize()
        }
    }

    /// Replaces prose text and skips SwiftUI intrinsic-size invalidation when wrapped dimensions are unchanged.
    func replaceProseText(from start: Int, with text: NSAttributedString) {
        let hadKnownFit = cachedFitWidth > 0 && cachedFitLineLimit == lineLimit
        let previousSize = cachedFitSize
        let width = cachedFitWidth
        guard replaceText(from: start, with: text, invalidateSize: !hadKnownFit) != nil else { return }
        if hadKnownFit {
            let nextSize = size(fitting: width)
            if nextSize != previousSize {
                invalidateIntrinsicContentSize()
            }
        }
    }

    func size(fitting width: CGFloat) -> CGSize {
        if cachedFitWidth == width && cachedFitVersion == textMutationVersion && cachedFitLineLimit == lineLimit {
            return cachedFitSize
        }
        guard let layoutManager, let textContainer else { return .zero }
        setColumn(width)
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        // It may have been asked only, and stay as wide as it is.
        if width != frame.width { needsLayout = true }
        let result = CGSize(width: ceil(used.width), height: ceil(used.maxY))
        cachedFitWidth = width
        cachedFitVersion = textMutationVersion
        cachedFitLineLimit = lineLimit
        cachedFitSize = result
        return result
    }

    /// Lines are as long as asked for, which is not how wide the view is until it was told so.
    private func setColumn(_ width: CGFloat) {
        guard let textContainer, textContainer.size.width != width else { return }
        isSettingColumn = true
        textContainer.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        isSettingColumn = false
    }

    /// Whether there is more text than the line limit shows.
    var isCut: Bool {
        guard lineLimit > 0, let layoutManager, let textContainer else { return false }
        return NSMaxRange(layoutManager.glyphRange(for: textContainer)) < layoutManager.numberOfGlyphs
            || layoutManager.truncatedGlyphRange(inLineFragmentForGlyphAt: max(0, layoutManager.numberOfGlyphs - 1)).location != NSNotFound
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // A text view answers to a new column by setting its own size again.
        if !isSettingColumn { setColumn(newSize.width) }
    }

    override func layout() {
        setColumn(frame.width)
        super.layout()
    }

    /// Lists are copied the way Markdown writes them.
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let textStorage else { return super.writeSelection(to: pboard, type: type) }
        let copied = selectedRanges.map { value in
            let text = NSMutableString()
            textStorage.enumerateAttributes(in: value.rangeValue) { attributes, range, _ in
                if let marker = attributes[.aiChatMarker] as? String {
                    text.append(marker)
                } else if attributes[.aiChatRule] != nil {
                    text.append(textStorage.mutableString.substring(with: range).replacingOccurrences(of: "\u{A0}", with: "---"))
                } else {
                    text.append(textStorage.mutableString.substring(with: range))
                }
            }
            return text.replacingOccurrences(of: "\u{2028}", with: "\n")
        }
        return pboard.setString(copied.joined(separator: "\n"), forType: .string)
    }
}

struct AIChatProseView: NSViewRepresentable {
    let prose: AIChatProse
    /// As narrow as its longest line, for a bubble.
    var isHugging = false
    var lineLimit = 0
    /// Told when the limit starts or stops to cut the text off.
    var onCut: ((Bool) -> Void)?

    final class Coordinator {
        var isCut = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AIChatProseTextView {
        let view = AIChatProseTextView(layoutManager: AIChatProseLayoutManager())
        view.lineLimit = lineLimit
        prose.show(in: view)
        return view
    }

    func updateNSView(_ view: AIChatProseTextView, context: Context) {
        view.lineLimit = lineLimit
        if view.prose !== prose { prose.show(in: view) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AIChatProseTextView, context: Context) -> CGSize? {
        var width = proposal.width ?? AIChatMetrics.columnWidth
        if !width.isFinite { width = AIChatMetrics.columnWidth }
        let size = nsView.size(fitting: max(1, width))
        if let onCut, nsView.isCut != context.coordinator.isCut {
            let isCut = nsView.isCut
            context.coordinator.isCut = isCut
            DispatchQueue.main.async { onCut(isCut) }
        }
        return CGSize(width: isHugging ? min(size.width, width) : width, height: size.height)
    }
}
