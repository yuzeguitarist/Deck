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

    final class Coordinator {
        weak var documentView: ZeroAGXTextDocumentView?
        var lastText: String = ""
        var lastLanguage: SmartTextService.CodeLanguage?
        var version: UInt64 = 0
        var checkpoints: [SmartTextService.SyntaxCheckpoint] = []
        var checkpointsComplete = false
        var colored = IndexSet()
        /// Set to true to stop the background checkpoint pass.
        var checkpointPassCancellation: OSAllocatedUnfairLock<Bool>?
        var observers: [NSObjectProtocol] = []
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> ZeroAGXTextScrollView {
        let scrollView = ZeroAGXTextScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.wantsLayer = true
        scrollView.layer?.backgroundColor = NSColor.clear.cgColor
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.layer?.backgroundColor = NSColor.clear.cgColor

        let docView = ZeroAGXTextDocumentView(frame: .zero)
        docView.wrapsLines = false
        docView.textInset = NSSize(width: 12, height: topInset)
        scrollView.documentView = docView
        scrollView.verticalScroller?.controlSize = .small
        scrollView.horizontalScroller?.controlSize = .small

        let coordinator = context.coordinator
        coordinator.documentView = docView
        docView.willCopySelection = { [weak coordinator] range in
            guard let coordinator else { return nil }
            return Self.materializedSelection(in: range, coordinator: coordinator)
        }
        docView.onVisibleCharacterRangeChange = { [weak coordinator] _ in
            guard let coordinator else { return }
            Self.colorVisibleText(coordinator: coordinator)
        }

        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            coordinator.observers.append(NotificationCenter.default.addObserver(
                forName: name,
                object: scrollView.contentView,
                queue: .main
            ) { [weak docView] _ in
                MainActor.assumeIsolated {
                    docView?.viewportDidChange()
                }
            })
        }
        return scrollView
    }

    func updateNSView(_ nsView: ZeroAGXTextScrollView, context: Context) {
        guard let docView = context.coordinator.documentView else { return }
        let desiredInset = NSSize(width: 12, height: topInset)
        if docView.textInset != desiredInset {
            docView.textInset = desiredInset
        }

        let coordinator = context.coordinator
        if coordinator.lastLanguage == language, coordinator.lastText == text {
            docView.viewportDidChange()
            return
        }
        coordinator.lastLanguage = language
        coordinator.lastText = text
        coordinator.version &+= 1
        coordinator.checkpointPassCancellation?.withLock { $0 = true }
        coordinator.checkpointPassCancellation = nil
        coordinator.colored = IndexSet()
        coordinator.checkpoints = [SmartTextService.SyntaxCheckpoint(offset: 0, state: .init())]
        coordinator.checkpointsComplete = false

        docView.clearForegroundRenderingAttributes()
        docView.setAttributedText(NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ]))
        docView.scrollToBeginning()

        let length = docView.textContentStorage.textStorage?.length ?? 0
        if length <= Self.synchronousPassLimit {
            coordinator.checkpoints = SmartTextService.shared.syntaxCheckpoints(in: Array(text.utf16), language: language)
            coordinator.checkpointsComplete = true
            Self.colorVisibleText(coordinator: coordinator)
            Self.colorVisibleTextAfterLayout(coordinator: coordinator)
            Self.setBindingAsyncIfNeeded($isHighlighting, to: false)
            return
        }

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

    private static func colorVisibleTextAfterLayout(coordinator: Coordinator) {
        let version = coordinator.version
        DispatchQueue.main.async { [weak coordinator] in
            MainActor.assumeIsolated {
                guard let coordinator, coordinator.version == version else { return }
                colorVisibleText(coordinator: coordinator)
            }
        }
    }

    private nonisolated static func startCheckpointPass(
        text: String,
        language: SmartTextService.CodeLanguage,
        cancellation: OSAllocatedUnfairLock<Bool>,
        completion: @escaping @MainActor ([SmartTextService.SyntaxCheckpoint]?) -> Void
    ) {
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

    private static func visibleCharacterRange(of docView: ZeroAGXTextDocumentView) -> NSRange? {
        guard let length = docView.textContentStorage.textStorage?.length, length > 0 else { return nil }
        let characters = docView.visibleUTF16CharacterRange() ?? NSRange(location: 0, length: min(length, 4_096))
        let start = max(0, characters.location - viewportMargin)
        let end = min(length, NSMaxRange(characters) + viewportMargin)
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    private static func colorVisibleText(coordinator: Coordinator) {
        guard let docView = coordinator.documentView,
              let range = visibleCharacterRange(of: docView) else { return }
        if !coordinator.checkpointsComplete {
            guard NSMaxRange(range) <= synchronousPassLimit else { return }
        }
        let missing = IndexSet(integersIn: range.location..<NSMaxRange(range)).subtracting(coordinator.colored)
        guard !missing.isEmpty else { return }
        for gap in missing.rangeView {
            let gapRange = NSRange(location: gap.lowerBound, length: gap.count)
            applyColors(in: gapRange, coordinator: coordinator) { tokenRange, color in
                docView.applyForegroundColor(color, forUTF16Range: tokenRange)
            }
        }
        coordinator.colored.formUnion(missing)
        docView.markTilesDirty()
    }

    private static func materializedSelection(in selection: NSRange, coordinator: Coordinator) -> NSAttributedString? {
        guard selection.length > 0,
              let storage = coordinator.documentView?.textContentStorage.textStorage,
              NSMaxRange(selection) <= storage.length else { return nil }
        let copy = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: selection))
        if coordinator.checkpointsComplete {
            applyColors(in: selection, coordinator: coordinator) { tokenRange, color in
                let localStart = max(0, tokenRange.location - selection.location)
                let localEnd = min(selection.length, NSMaxRange(tokenRange) - selection.location)
                if localEnd > localStart {
                    copy.addAttribute(.foregroundColor, value: color, range: NSRange(location: localStart, length: localEnd - localStart))
                }
            }
        }
        return copy
    }

    private static func applyColors(
        in range: NSRange,
        coordinator: Coordinator,
        _ apply: (NSRange, NSColor) -> Void
    ) {
        guard let storage = coordinator.documentView?.textContentStorage.textStorage,
              let language = coordinator.lastLanguage else { return }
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

    static func dismantleNSView(_ nsView: ZeroAGXTextScrollView, coordinator: Coordinator) {
        coordinator.checkpointPassCancellation?.withLock { $0 = true }
        coordinator.checkpointPassCancellation = nil
        coordinator.observers.forEach(NotificationCenter.default.removeObserver)
        coordinator.observers = []
        if let docView = coordinator.documentView {
            docView.willCopySelection = nil
            docView.onVisibleCharacterRangeChange = nil
            docView.releaseTiles()
            docView.setAttributedText(NSAttributedString(string: ""))
        }
        coordinator.checkpoints = []
        coordinator.lastText = ""
        nsView.documentView = nil
        coordinator.documentView = nil
    }
}
