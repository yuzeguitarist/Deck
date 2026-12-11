// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import os

struct CodeTextView: View {
    let text: String
    let language: SmartTextService.CodeLanguage
    var topInset: CGFloat = 10

    @State private var isHighlighting = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            CodeTextKitView(
                text: text,
                language: language,
                topInset: topInset,
                isHighlighting: $isHighlighting
            )

            if isHighlighting {
                ProgressView()
                    .controlSize(.mini)
                    .padding(8)
            }
        }
    }
}

/// Code preview that stays responsive for documents of any size.
///
/// - Layout is non-contiguous, so only what is on screen is laid out.
/// - Highlighting never builds a colored copy of the document. One background pass
///   records scanner checkpoints; each time the viewport changes, only the visible
///   characters are scanned (from the nearest checkpoint) and colored with layout
///   manager temporary attributes, which do not invalidate layout.
/// - Copying a selection writes real color attributes for that range first, so
///   rich-text pastes keep their colors.
private struct CodeTextKitView: NSViewRepresentable {
    let text: String
    let language: SmartTextService.CodeLanguage
    let topInset: CGFloat
    @Binding var isHighlighting: Bool

    /// Below this size the checkpoint pass is fast enough to run inline.
    private static let synchronousPassLimit = 65_536
    /// Extra characters colored above and below the viewport to avoid flashes while scrolling.
    private static let viewportMargin = 2_048

    final class HighlightingTextView: NSTextView {
        var willCopySelection: ((NSRange) -> Void)?

        override func copy(_ sender: Any?) {
            willCopySelection?(selectedRange())
            super.copy(sender)
        }
    }

    final class Coordinator {
        weak var textView: HighlightingTextView?
        var lastText: String = ""
        var lastLanguage: SmartTextService.CodeLanguage?
        var version: UInt64 = 0
        var checkpoints: [SmartTextService.SyntaxCheckpoint] = []
        var checkpointsComplete = false
        var colored = IndexSet()
        var materialized = IndexSet()
        /// Set to true to stop the background checkpoint pass.
        var checkpointPassCancellation: OSAllocatedUnfairLock<Bool>?
        var observers: [NSObjectProtocol] = []
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder

        let textView = HighlightingTextView()
        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.usesFindBar = true
        textView.textContainerInset = NSSize(width: 12, height: topInset)
        textView.textContainer?.lineFragmentPadding = 0

        // Code: no wrapping, horizontal scrolling.
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = .zero
        textView.autoresizingMask = []

        if let container = textView.textContainer {
            container.widthTracksTextView = false
            container.heightTracksTextView = false
            container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        // Stay in TextKit 2 (never access `.layoutManager`) to avoid TextKit 1 Whippet AGX GPU promotion.

        scrollView.documentView = textView
        scrollView.verticalScroller?.controlSize = .small
        scrollView.horizontalScroller?.controlSize = .small

        let coordinator = context.coordinator
        coordinator.textView = textView
        textView.willCopySelection = { [weak coordinator] range in
            guard let coordinator else { return }
            Self.materializeColors(in: range, coordinator: coordinator)
        }
        // Scrolling changes the clip view's bounds; resizing changes its frame.
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            coordinator.observers.append(NotificationCenter.default.addObserver(
                forName: name,
                object: scrollView.contentView,
                queue: .main
            ) { [weak coordinator] _ in
                MainActor.assumeIsolated {
                    guard let coordinator else { return }
                    Self.colorVisibleText(coordinator: coordinator)
                }
            })
        }
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }
        let desiredInset = NSSize(width: 12, height: topInset)
        if textView.textContainerInset != desiredInset {
            textView.textContainerInset = desiredInset
        }

        let coordinator = context.coordinator
        // Avoid expensive work on unrelated state updates (e.g. the "Copied" badge).
        if coordinator.lastLanguage == language, coordinator.lastText == text {
            return
        }
        coordinator.lastLanguage = language
        coordinator.lastText = text
        coordinator.version &+= 1
        coordinator.checkpointPassCancellation?.withLock { $0 = true }
        coordinator.checkpointPassCancellation = nil
        coordinator.colored = IndexSet()
        coordinator.materialized = IndexSet()
        coordinator.checkpoints = [SmartTextService.SyntaxCheckpoint(offset: 0, state: .init())]
        coordinator.checkpointsComplete = false

        if let textLayoutManager = textView.textLayoutManager,
           let contentManager = textLayoutManager.textContentManager {
            textLayoutManager.removeRenderingAttribute(.foregroundColor, for: contentManager.documentRange)
        }
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.labelColor
        ]))
        textView.scrollToBeginningOfDocument(nil)

        let length = textView.textStorage?.length ?? 0
        if length <= Self.synchronousPassLimit {
            coordinator.checkpoints = SmartTextService.shared.syntaxCheckpoints(in: Array(text.utf16), language: language)
            coordinator.checkpointsComplete = true
            Self.colorVisibleText(coordinator: coordinator)
            Self.colorVisibleTextAfterLayout(coordinator: coordinator)
            Self.setBindingAsyncIfNeeded($isHighlighting, to: false)
            return
        }

        // Color the first screen right away from checkpoint 0, then index the rest.
        Self.colorVisibleText(coordinator: coordinator)
        Self.colorVisibleTextAfterLayout(coordinator: coordinator)
        Self.setBindingAsyncIfNeeded($isHighlighting, to: true)
        let version = coordinator.version
        let binding = $isHighlighting
        let cancellation = OSAllocatedUnfairLock(initialState: false)
        coordinator.checkpointPassCancellation = cancellation
        Self.startCheckpointPass(text: text, language: language, cancellation: cancellation) { checkpoints in
            guard coordinator.version == version, let checkpoints else { return }
            coordinator.checkpoints = checkpoints
            coordinator.checkpointsComplete = true
            coordinator.colored = IndexSet()
            Self.colorVisibleText(coordinator: coordinator)
            Self.setBindingAsyncIfNeeded(binding, to: false)
        }
    }

    /// The first `updateNSView` can run before the view has a size, when only the first
    /// characters count as visible; color again once layout has happened.
    private static func colorVisibleTextAfterLayout(coordinator: Coordinator) {
        let version = coordinator.version
        DispatchQueue.main.async { [weak coordinator] in
            MainActor.assumeIsolated {
                guard let coordinator, coordinator.version == version else { return }
                colorVisibleText(coordinator: coordinator)
            }
        }
    }

    /// Built from a nonisolated factory so the work item does not inherit MainActor
    /// isolation (it runs on a global queue and hops back before touching AppKit).
    private nonisolated static func startCheckpointPass(
        text: String,
        language: SmartTextService.CodeLanguage,
        cancellation: OSAllocatedUnfairLock<Bool>,
        completion: @escaping @MainActor ([SmartTextService.SyntaxCheckpoint]?) -> Void
    ) {
        // The closure owns only the text, the flag and the completion; nothing refers
        // back to it, so everything is released when it finishes.
        DispatchQueue.global(qos: .userInitiated).async {
            let cancelled = { cancellation.withLock { $0 } }
            let units = Array(text.utf16)
            let checkpoints = SmartTextService.shared.syntaxCheckpoints(in: units, language: language, isCancelled: cancelled)
            let result = cancelled() ? nil : checkpoints
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(result) }
            }
        }
    }

    /// Character range currently on screen plus a margin, clamped to the document (pure TextKit 2).
    private static func visibleCharacterRange(of textView: NSTextView) -> NSRange? {
        guard let textLayoutManager = textView.textLayoutManager,
              let contentStorage = textView.textContentStorage,
              let length = textView.textStorage?.length, length > 0 else { return nil }
        let docStart = contentStorage.documentRange.location
        let characters: NSRange
        if let viewportRange = textLayoutManager.textViewportLayoutController.viewportRange {
            let loc = contentStorage.offset(from: docStart, to: viewportRange.location)
            let end = contentStorage.offset(from: docStart, to: viewportRange.endLocation)
            characters = NSRange(location: max(0, loc), length: max(0, end - loc))
        } else {
            characters = NSRange(location: 0, length: min(length, 4_096))
        }
        let start = max(0, characters.location - viewportMargin)
        let end = min(length, NSMaxRange(characters) + viewportMargin)
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    private static func textRange(for nsRange: NSRange, in contentStorage: NSTextContentStorage) -> NSTextRange? {
        let docStart = contentStorage.documentRange.location
        guard let start = contentStorage.location(docStart, offsetBy: nsRange.location),
              let end = contentStorage.location(start, offsetBy: nsRange.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    private static func colorVisibleText(coordinator: Coordinator) {
        guard let textView = coordinator.textView,
              let range = visibleCharacterRange(of: textView) else { return }
        if !coordinator.checkpointsComplete {
            // Until the pass finishes only checkpoint 0 is known; scanning from it is
            // cheap only near the top of the document.
            guard NSMaxRange(range) <= synchronousPassLimit else { return }
        }
        let missing = IndexSet(integersIn: range.location..<NSMaxRange(range)).subtracting(coordinator.colored)
        guard !missing.isEmpty,
              let textLayoutManager = textView.textLayoutManager,
              let contentStorage = textView.textContentStorage else { return }
        for gap in missing.rangeView {
            let gapRange = NSRange(location: gap.lowerBound, length: gap.count)
            applyColors(in: gapRange, coordinator: coordinator) { range, color in
                if let textRange = Self.textRange(for: range, in: contentStorage) {
                    textLayoutManager.addRenderingAttribute(.foregroundColor, value: color, for: textRange)
                }
            }
        }
        coordinator.colored.formUnion(missing)
    }

    private static func materializeColors(in selection: NSRange, coordinator: Coordinator) {
        guard selection.length > 0, coordinator.checkpointsComplete,
              let storage = coordinator.textView?.textStorage else { return }
        let missing = IndexSet(integersIn: selection.location..<NSMaxRange(selection)).subtracting(coordinator.materialized)
        guard !missing.isEmpty else { return }
        storage.beginEditing()
        for gap in missing.rangeView {
            applyColors(in: NSRange(location: gap.lowerBound, length: gap.count), coordinator: coordinator) { range, color in
                storage.addAttribute(.foregroundColor, value: color, range: range)
            }
        }
        storage.endEditing()
        coordinator.materialized.formUnion(missing)
    }

    private static func applyColors(
        in range: NSRange,
        coordinator: Coordinator,
        _ apply: (NSRange, NSColor) -> Void
    ) {
        guard let storage = coordinator.textView?.textStorage, let language = coordinator.lastLanguage else { return }
        let plan = SmartTextService.syntaxViewportWindow(
            for: range,
            checkpoints: coordinator.checkpoints,
            documentLength: storage.length
        )
        var units = [UInt16](repeating: 0, count: plan.units.length)
        units.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            (storage.string as NSString).getCharacters(base, range: plan.units)
        }
        SmartTextService.shared.enumerateSyntaxColors(
            window: units,
            windowOffset: plan.units.location,
            from: plan.checkpoint,
            covering: range,
            language: language,
            apply
        )
    }

    private static func setBindingAsyncIfNeeded(_ binding: Binding<Bool>, to newValue: Bool) {
        guard binding.wrappedValue != newValue else { return }
        DispatchQueue.main.async {
            binding.wrappedValue = newValue
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.checkpointPassCancellation?.withLock { $0 = true }
        coordinator.checkpointPassCancellation = nil
        coordinator.observers.forEach(NotificationCenter.default.removeObserver)
        coordinator.observers = []
        coordinator.textView?.willCopySelection = nil
        coordinator.textView?.textStorage?.setAttributedString(NSAttributedString(string: ""))
        coordinator.checkpoints = []
        coordinator.lastText = ""
        nsView.documentView = nil
        coordinator.textView = nil
    }
}
