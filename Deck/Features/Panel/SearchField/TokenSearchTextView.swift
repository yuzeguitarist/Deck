// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Search field that renders rule tokens as colored pills and supports structured deletion.

import AppKit
import SwiftUI

final class SearchRulePillAttachment: NSTextAttachment {
    let kind: SearchRuleKind

    @available(*, unavailable)
    nonisolated override init(data contentData: Data?, ofType uti: String?) {
        fatalError("init(data:ofType:) has not been implemented")
    }

    init(kind: SearchRuleKind) {
        self.kind = kind
        super.init(data: nil, ofType: nil)

        // Use an image attachment so it renders reliably even when focus is lost.
        self.image = makePillImage(text: kind.tokenText, color: kind.pillColor)

        // Nudge up to align with the baseline
        self.bounds = NSRect(x: 0, y: -3, width: self.image?.size.width ?? 0, height: self.image?.size.height ?? 0)
    }

    @available(*, unavailable)
    nonisolated required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func makePillImage(text: String, color: NSColor) -> NSImage {
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let textSize = (text as NSString).size(withAttributes: attrs)

        let horizontalPadding: CGFloat = 8
        let verticalPadding: CGFloat = 4
        let height = ceil(textSize.height + verticalPadding)
        let width = ceil(textSize.width + horizontalPadding)

        let size = NSSize(width: width, height: height)
        let image = NSImage(size: size)
        image.lockFocus()

        let rect = NSRect(origin: .zero, size: size)
        let radius = height / 2
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        color.withAlphaComponent(0.9).setFill()
        path.fill()

        // Text color: black or white depending on background brightness
        let textColor: NSColor
        if let rgb = color.usingColorSpace(.deviceRGB) {
            var hue: CGFloat = 0
            var sat: CGFloat = 0
            var bri: CGFloat = 0
            var alp: CGFloat = 0
            rgb.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alp)
            textColor = bri > 0.7 ? .black : .white
        } else {
            textColor = .white
        }

        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]

        let textRect = NSRect(
            x: (width - textSize.width) / 2,
            y: (height - textSize.height) / 2 - 0.5,
            width: textSize.width,
            height: textSize.height
        )
        (text as NSString).draw(in: textRect, withAttributes: textAttrs)

        image.unlockFocus()
        return image
    }
}

// MARK: - Custom NSTextView

final class DeckSearchTextView: NSTextView {
    var onRequestRulePicker: ((Int) -> Void)?
    var onRuleHintCommit: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var isRuleHintVisible: Bool = false
    private let rulePrefixes = ["app:", "date:", "type:", "lang:", "len:", "-app:", "-date:", "-type:", "-lang:", "-len:"]

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            onFocusChange?(true)
            // Only deselect when everything is selected, so clicking to place the caret is not forced to the end.
            let current = selectedRange()
            if current.length > 0, current.location == 0 {
                let len = (string as NSString).length
                if current.length == len {
                    setSelectedRange(NSRange(location: len, length: 0))
                }
            }
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            onFocusChange?(false)
        }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           event.characters == "/" {

            let sel = selectedRange()
            if sel.length == 0, shouldTriggerRulePicker(at: sel.location) {
                onRequestRulePicker?(sel.location)
                return
            }
        }

        super.keyDown(with: event)

        // While the hint is visible, typing a space means "rule value finished"; close the hint popup.
        if isRuleHintVisible,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           event.characters == " " {
            DispatchQueue.main.async { [weak self] in
                self?.onRuleHintCommit?()
            }
        }
    }

    private func shouldTriggerRulePicker(at insertionIndex: Int) -> Bool {
        if insertionIndex <= 0 { return true }
        guard let storage = textStorage else { return false }

        let s = storage.string
        let ns = s as NSString
        let len = ns.length
        if insertionIndex > len { return false }

        let prevRange = ns.rangeOfComposedCharacterSequence(at: insertionIndex - 1)
        let prev = ns.substring(with: prevRange)

        // The rule only triggers after whitespace
        if prev.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) {
            return true
        }

        return false
    }
}

// MARK: - NSViewRepresentable

struct TokenSearchTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var shouldFocus: Bool

    let focusRefreshToken: Int
    let selectAllToken: Int

    @Binding var pendingRuleInsertKind: SearchRuleKind?
    let ruleInsertionIndex: Int

    let isRuleHintVisible: Bool

    let onTextChange: () -> Void
    let onRequestRulePicker: (Int) -> Void
    let onRuleHintCommit: () -> Void
    let onFocusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder

        let textView = DeckSearchTextView()
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = false
        textView.allowsUndo = true
        textView.font = NSFont.systemFont(ofSize: 14)
        textView.textColor = NSColor.textColor
        textView.insertionPointColor = NSColor.textColor
        textView.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 14),
            .foregroundColor: NSColor.textColor
        ]
        textView.textContainerInset = NSSize(width: 0, height: 3)
        textView.frame = NSRect(x: 0, y: 0, width: 200, height: 22)

        if let container = textView.textContainer {
            container.maximumNumberOfLines = 1
            container.lineBreakMode = .byClipping
            container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: 22)
            container.widthTracksTextView = false
        }

        textView.textStorage?.setAttributedString(context.coordinator.makeAttributedString(from: text))

        textView.onRequestRulePicker = onRequestRulePicker
        textView.onRuleHintCommit = onRuleHintCommit
        textView.onFocusChange = onFocusChange
        textView.isRuleHintVisible = isRuleHintVisible

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        _ = focusRefreshToken
        _ = selectAllToken

        guard let textView = nsView.documentView as? DeckSearchTextView else { return }
        let contentSize = nsView.contentView.bounds.size
        if textView.frame.size != contentSize {
            textView.frame = NSRect(origin: .zero, size: contentSize)
        }

        textView.isRuleHintVisible = isRuleHintVisible

        // Sync text (avoids loops: Coordinator sets isProgrammaticUpdate)
        let current = context.coordinator.serializeAttributedString(textView.textStorage ?? NSAttributedString())
        if current != text {
            context.coordinator.isProgrammaticUpdate = true
            textView.textStorage?.setAttributedString(context.coordinator.makeAttributedString(from: text))
            context.coordinator.isProgrammaticUpdate = false
            let len = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: len, length: 0))
        }

        // Handle rule insertion (avoids mutating binding state directly in updateNSView)
        if let kind = pendingRuleInsertKind, !context.coordinator.isInsertScheduled {
            context.coordinator.isInsertScheduled = true
            DispatchQueue.main.async { [weak textView] in
                guard let textView else { return }
                context.coordinator.insertRuleToken(kind: kind, into: textView, at: ruleInsertionIndex)
                DispatchQueue.main.async {
                    pendingRuleInsertKind = nil
                    context.coordinator.isInsertScheduled = false
                }
            }
        }

        if shouldFocus {
            if textView.window?.firstResponder != textView {
                textView.window?.makeFirstResponder(textView)
            }
        } else {
            if textView.window?.firstResponder == textView {
                textView.window?.makeFirstResponder(nil)
            }
        }

        if selectAllToken != context.coordinator.lastSelectAllToken {
            context.coordinator.lastSelectAllToken = selectAllToken
            let len = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: 0, length: len))
        }
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, NSTextViewDelegate {
        let parent: TokenSearchTextView

        var isProgrammaticUpdate: Bool = false
        var lastSelectAllToken: Int = 0
        var isInsertScheduled: Bool = false
        private let rulePrefixes = ["app:", "date:", "type:", "lang:", "len:", "-app:", "-date:", "-type:", "-lang:", "-len:"]
        private let ruleMarkerText = String(SearchRuleToken.marker)

        init(parent: TokenSearchTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate else { return }
            guard let tv = notification.object as? NSTextView else { return }

            let serialized = serializeAttributedString(tv.textStorage ?? NSAttributedString())
            if parent.text != serialized {
                parent.text = serialized
            }
            parent.onTextChange()
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // Backspace: delete token + value + trailing space
            if commandSelector == #selector(NSResponder.deleteBackward(_:)) {
                return handleDeleteBackward(textView)
            }

            if commandSelector == #selector(NSResponder.deleteForward(_:)) {
                return handleDeleteForward(textView)
            }

            if commandSelector == #selector(NSResponder.insertNewline(_:)) ||
                commandSelector == #selector(NSResponder.insertLineBreak(_:)) {
                return true
            }

            return false
        }

        private func handleDeleteBackward(_ textView: NSTextView) -> Bool {
            let sel = textView.selectedRange()
            if sel.length > 0 { return false }
            if sel.location <= 0 { return false }

            let text = textView.string
            if let match = matchRulePrefixEnding(at: sel.location, in: text) {
                deleteRule(in: textView, prefixStart: match.start, valueStart: match.end)
                return true
            }

            return false
        }

        private func handleDeleteForward(_ textView: NSTextView) -> Bool {
            let sel = textView.selectedRange()
            if sel.length > 0 { return false }

            let text = textView.string
            if let match = matchRulePrefixStarting(at: sel.location, in: text) {
                deleteRule(in: textView, prefixStart: match.start, valueStart: match.end)
                return true
            }

            return false
        }

        private func deleteRule(in textView: NSTextView, prefixStart: Int, valueStart: Int) {
            guard let storage = textView.textStorage else { return }
            let len = storage.length
            if prefixStart < 0 || prefixStart >= len { return }

            var end = min(max(valueStart, 0), len)
            let ns = storage.string as NSString

            while end < len {
                let ch = ns.substring(with: NSRange(location: end, length: 1))
                if ch.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) {
                    break
                }
                end += 1
            }

            if end < len {
                let ch = ns.substring(with: NSRange(location: end, length: 1))
                if ch.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) {
                    end += 1
                }
            }

            let range = NSRange(location: prefixStart, length: max(0, end - prefixStart))
            storage.deleteCharacters(in: range)
            textView.setSelectedRange(NSRange(location: prefixStart, length: 0))

            let serialized = serializeAttributedString(storage)
            if parent.text != serialized {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.parent.text = serialized
                    self.parent.onTextChange()
                }
            }
        }

        private func matchRulePrefixEnding(at location: Int, in text: String) -> (start: Int, end: Int)? {
            let ns = text as NSString
            let len = ns.length
            let loc = min(max(location, 0), len)
            let markerLen = (ruleMarkerText as NSString).length

            for prefix in rulePrefixes {
                let pLen = (prefix as NSString).length
                guard loc >= pLen + markerLen else { continue }
                let prefixStart = loc - pLen
                let markerStart = prefixStart - markerLen
                guard markerStart >= 0 else { continue }

                let marker = ns.substring(with: NSRange(location: markerStart, length: markerLen))
                guard marker == ruleMarkerText else { continue }

                if markerStart > 0 {
                    let prev = ns.character(at: markerStart - 1)
                    guard let scalar = UnicodeScalar(Int(prev)),
                          CharacterSet.whitespacesAndNewlines.contains(scalar) else {
                        continue
                    }
                }
                let candidate = ns.substring(with: NSRange(location: prefixStart, length: pLen))
                if candidate == prefix {
                    return (markerStart, loc)
                }
            }
            return nil
        }

        private func matchRulePrefixStarting(at location: Int, in text: String) -> (start: Int, end: Int)? {
            let ns = text as NSString
            let len = ns.length
            let loc = min(max(location, 0), len)
            let markerLen = (ruleMarkerText as NSString).length

            for prefix in rulePrefixes {
                let pLen = (prefix as NSString).length
                guard pLen > 0 else { continue }

                // Case 1: caret at marker start
                if loc + markerLen + pLen <= len {
                    let marker = ns.substring(with: NSRange(location: loc, length: markerLen))
                    if marker == ruleMarkerText {
                        let candidate = ns.substring(with: NSRange(location: loc + markerLen, length: pLen))
                        if candidate == prefix {
                            if loc > 0 {
                                let prev = ns.character(at: loc - 1)
                                guard let scalar = UnicodeScalar(Int(prev)),
                                      CharacterSet.whitespacesAndNewlines.contains(scalar) else {
                                    continue
                                }
                            }
                            return (loc, loc + markerLen + pLen)
                        }
                    }
                }

                // Case 2: caret at prefix start (marker is immediately before)
                if loc >= markerLen, loc + pLen <= len {
                    let markerStart = loc - markerLen
                    let marker = ns.substring(with: NSRange(location: markerStart, length: markerLen))
                    if marker == ruleMarkerText {
                        let candidate = ns.substring(with: NSRange(location: loc, length: pLen))
                        if candidate == prefix {
                            if markerStart > 0 {
                                let prev = ns.character(at: markerStart - 1)
                                guard let scalar = UnicodeScalar(Int(prev)),
                                      CharacterSet.whitespacesAndNewlines.contains(scalar) else {
                                    continue
                                }
                            }
                            return (markerStart, loc + pLen)
                        }
                    }
                }
            }
            return nil
        }

        // MARK: - Token insert / serialize

        func insertRuleToken(kind: SearchRuleKind, into textView: NSTextView, at insertionIndex: Int) {
            guard let storage = textView.textStorage else { return }

            let idx: Int = {
                let selected = textView.selectedRange()
                if selected.location != NSNotFound {
                    return min(max(selected.location, 0), storage.length)
                }
                return min(max(insertionIndex, 0), storage.length)
            }()
            let attr = NSAttributedString(
                string: ruleMarkerText + kind.tokenText,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 14),
                    .foregroundColor: NSColor.labelColor
                ]
            )

            isProgrammaticUpdate = true
            storage.insert(attr, at: idx)
            textView.setSelectedRange(NSRange(location: idx + attr.length, length: 0))
            isProgrammaticUpdate = false

            let serialized = serializeAttributedString(storage)
            if parent.text != serialized {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.parent.text = serialized
                    self.parent.onTextChange()
                }
            }
        }

        func serializeAttributedString(_ attr: NSAttributedString) -> String {
            attr.string
        }

        func makeAttributedString(from text: String) -> NSAttributedString {
            let font = NSFont.systemFont(ofSize: 14)

            let baseAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.textColor
            ]
            return NSAttributedString(string: text, attributes: baseAttrs)
        }
    }
}
