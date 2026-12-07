// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// AppKit-backed composer used by the AI chat input.

import SwiftUI
import AppKit
import Combine

@MainActor
final class AIChatComposerState: ObservableObject {
    @Published var text: String = ""
    @Published private(set) var measuredHeight: CGFloat = AIChatComposerMetrics.minHeight
    @Published var isComposing = false
    @Published private(set) var clearToken: UInt64 = 0

    var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasSendableText: Bool {
        !trimmedText.isEmpty
    }

    func clear() {
        guard !text.isEmpty || isComposing else { return }
        text = ""
        isComposing = false
        clearToken &+= 1
    }

    func updateMeasuredHeight(_ nextHeight: CGFloat) {
        guard abs(measuredHeight - nextHeight) > 0.5 else { return }
        measuredHeight = nextHeight
    }

    func updateCompositionState(_ nextValue: Bool) {
        guard isComposing != nextValue else { return }
        isComposing = nextValue
    }
}

struct AIChatComposerTextView: View {
    @ObservedObject var composer: AIChatComposerState
    let placeholder: String
    let focusToken: Int
    let onSubmit: () -> Void

    @State private var measuredHeight: CGFloat = AIChatComposerMetrics.minHeight

    var body: some View {
        ZStack(alignment: .topLeading) {
            AIChatComposerRepresentable(
                text: $composer.text,
                isComposing: $composer.isComposing,
                clearToken: composer.clearToken,
                measuredHeight: $measuredHeight,
                focusToken: focusToken,
                onSubmit: onSubmit
            )
            .frame(height: measuredHeight)

            if composer.text.isEmpty && !composer.isComposing {
                Text(placeholder)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary.opacity(0.72))
                    .padding(.top, 4)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            composer.updateMeasuredHeight(measuredHeight)
        }
        .onChange(of: measuredHeight) { _, newValue in
            composer.updateMeasuredHeight(newValue)
        }
    }
}

enum AIChatComposerMetrics {
    static let font = NSFont.systemFont(ofSize: 14)
    static let minHeight: CGFloat = 22
    static let verticalInset: CGFloat = 3
    static let maxVisibleLines = 5
}

private struct AIChatComposerRepresentable: NSViewRepresentable {
    @Binding var text: String
    @Binding var isComposing: Bool
    let clearToken: UInt64
    @Binding var measuredHeight: CGFloat
    let focusToken: Int
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.contentInsets = NSEdgeInsets()

        let textView = AIChatComposerNSTextView()
        textView.delegate = context.coordinator
        textView.submitAction = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onSubmit()
        }
        textView.compositionStateChanged = { [weak coordinator = context.coordinator] isComposing in
            coordinator?.updateCompositionState(isComposing)
        }
        textView.font = AIChatComposerMetrics.font
        textView.drawsBackground = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFindBar = false
        textView.allowsUndo = true
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.textContainerInset = NSSize(width: 0, height: AIChatComposerMetrics.verticalInset)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: NSView.noIntrinsicMetric, height: .greatestFiniteMagnitude)
        textView.minSize = NSSize(width: 0, height: AIChatComposerMetrics.minHeight)
        textView.string = text

        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false

        scrollView.documentView = textView
        context.coordinator.updateHeight(for: textView, in: scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? AIChatComposerNSTextView else { return }

        if clearToken != context.coordinator.lastAppliedClearToken {
            context.coordinator.lastAppliedClearToken = clearToken
            context.coordinator.applyExternalText(text, to: textView, in: scrollView)
        } else if textView.hasMarkedText() {
            // Keep IME marked text owned by AppKit until composition commits.
            context.coordinator.updateCompositionState(true)
            context.coordinator.updateHeight(for: textView, in: scrollView)
        } else if !context.coordinator.isApplyingTextChange, textView.string != text {
            context.coordinator.applyExternalText(text, to: textView, in: scrollView)
        } else {
            context.coordinator.updateHeight(for: textView, in: scrollView)
        }

        context.coordinator.applyFocusIfNeeded(to: textView, focusToken: focusToken)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.isDismantled = true
        guard let textView = scrollView.documentView as? AIChatComposerNSTextView else { return }
        textView.delegate = nil
        textView.submitAction = nil
        textView.compositionStateChanged = nil
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AIChatComposerRepresentable
        var isDismantled = false
        var isApplyingTextChange = false
        var lastAppliedClearToken: UInt64
        private var lastAppliedFocusToken = 0

        init(parent: AIChatComposerRepresentable) {
            self.parent = parent
            self.lastAppliedClearToken = parent.clearToken
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? AIChatComposerNSTextView,
                  let scrollView = textView.enclosingScrollView else { return }

            isApplyingTextChange = true
            parent.text = textView.string
            isApplyingTextChange = false
            updateCompositionState(textView.hasMarkedText())
            updateHeight(for: textView, in: scrollView)
        }

        func textDidBeginEditing(_ notification: Notification) {
            guard let textView = notification.object as? AIChatComposerNSTextView,
                  let scrollView = textView.enclosingScrollView else { return }
            updateCompositionState(textView.hasMarkedText())
            updateHeight(for: textView, in: scrollView)
        }

        func applyExternalText(_ externalText: String, to textView: AIChatComposerNSTextView, in scrollView: NSScrollView) {
            isApplyingTextChange = true
            textView.string = externalText
            let location = externalText.utf16.count
            textView.setSelectedRange(NSRange(location: location, length: 0))
            isApplyingTextChange = false
            updateCompositionState(textView.hasMarkedText())
            updateHeight(for: textView, in: scrollView)
        }

        func updateCompositionState(_ nextValue: Bool) {
            guard parent.isComposing != nextValue else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !isDismantled else { return }
                parent.isComposing = nextValue
            }
        }

        func applyFocusIfNeeded(to textView: AIChatComposerNSTextView, focusToken: Int) {
            guard focusToken != lastAppliedFocusToken else { return }
            lastAppliedFocusToken = focusToken

            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, !isDismantled, let textView,
                      let window = textView.window, window.isKeyWindow else { return }
                if let responder = window.firstResponder, responder === textView {
                    return
                }
                window.makeFirstResponder(textView)
            }
        }

        func updateHeight(for textView: AIChatComposerNSTextView, in scrollView: NSScrollView) {
            let metrics = textView.layoutMetrics(maxVisibleLines: AIChatComposerMetrics.maxVisibleLines)
            if abs(parent.measuredHeight - metrics.height) > 0.5 {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !isDismantled else { return }
                    parent.measuredHeight = metrics.height
                }
            }

            if scrollView.hasVerticalScroller != metrics.requiresVerticalScroller {
                scrollView.hasVerticalScroller = metrics.requiresVerticalScroller
            }
        }
    }
}

private final class AIChatComposerNSTextView: NSTextView {
    var submitAction: (() -> Void)?
    var compositionStateChanged: ((Bool) -> Void)?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        compositionStateChanged?(hasMarkedText())
    }

    override func unmarkText() {
        super.unmarkText()
        compositionStateChanged?(hasMarkedText())
    }

    override func doCommand(by selector: Selector) {
        if selector == #selector(insertNewline(_:)) {
            let modifiers = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
            if hasMarkedText() || modifiers.contains(.shift) {
                super.doCommand(by: selector)
                return
            }

            submitAction?()
            return
        }

        super.doCommand(by: selector)
    }

    func layoutMetrics(maxVisibleLines: Int) -> (height: CGFloat, requiresVerticalScroller: Bool) {
        guard let textContainer = textContainer,
              let layoutManager = layoutManager else {
            return (AIChatComposerMetrics.minHeight, false)
        }

        let containerWidth = max(bounds.width, 1)
        textContainer.containerSize = NSSize(width: containerWidth, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)

        let usedRect = layoutManager.usedRect(for: textContainer)
        let lineHeight = layoutManager.defaultLineHeight(for: font ?? AIChatComposerMetrics.font)
        let insetHeight = textContainerInset.height * 2
        let minHeight = max(ceil(lineHeight + insetHeight), AIChatComposerMetrics.minHeight)
        let maxHeight = ceil(lineHeight * CGFloat(maxVisibleLines) + insetHeight)
        let contentHeight = ceil(usedRect.height + insetHeight)
        return (min(max(contentHeight, minHeight), maxHeight), contentHeight > maxHeight + 0.5)
    }
}
