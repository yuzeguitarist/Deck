// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import os

struct SmartContentBadge: View {
    let analysis: SmartTextService.DetectionResult
    var isMarkdown: Bool = false
    var calculationResult: SmartTextService.CalculationResult? = nil

    var body: some View {
        HStack(spacing: 4) {
            // Computed result is shown first.
            if let calc = calculationResult {
                CalculationBadge(result: calc)
            }

            if isMarkdown {
                Badge(icon: "doc.richtext", text: "MD", color: .indigo)
            }

            if analysis.jwt != nil {
                Badge(icon: "key.fill", text: "JWT", color: .orange)
            }

            if let language = analysis.codeLanguage {
                Badge(icon: language.icon, text: language.rawValue, color: .purple)
            }

            if !analysis.emails.isEmpty {
                Badge(icon: "envelope", text: "\(analysis.emails.count)", color: .blue)
            }

            if !analysis.phones.isEmpty {
                Badge(icon: "phone", text: "\(analysis.phones.count)", color: .green)
            }

            if !analysis.urls.isEmpty && analysis.codeLanguage == nil {
                Badge(icon: "link", text: "\(analysis.urls.count)", color: .orange)
            }
        }
    }

    private struct Badge: View {
        let icon: String
        let text: String
        let color: Color

        var body: some View {
            HStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 8))
                if text != "1" {
                    Text(text)
                        .font(.system(size: 9, weight: .medium))
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
        }
    }

    private struct CalculationBadge: View {
        let result: SmartTextService.CalculationResult

        var body: some View {
            HStack(spacing: 3) {
                Image(systemName: "equal")
                    .font(.system(size: 8, weight: .bold))
                Text(result.formattedResult)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.cyan.opacity(0.15))
            .foregroundStyle(.cyan)
            .clipShape(Capsule())
        }
    }
}

struct SmartContentDetailView: View {
    let analysis: SmartTextService.DetectionResult
    let text: String
    var edgeToEdgeCode: Bool = false
    var floatingCodeHeader: Bool = false
    var standaloneCodeHeight: CGFloat? = nil
    
    @State private var showCopied = false
    @State private var isCodeCopied = false
    @State private var codeCopyResetTask: Task<Void, Never>?
    
    var body: some View {
        VStack(alignment: .leading, spacing: Const.space12) {
            if let language = analysis.codeLanguage {
                codeSection(language: language)
            }

            if let jwt = analysis.jwt {
                jwtSection(jwt)
            }
            
            if !analysis.emails.isEmpty {
                detectedSection(
                    title: "邮箱地址",
                    icon: "envelope.fill",
                    items: analysis.emails,
                    color: .blue
                )
            }
            
            if !analysis.phones.isEmpty {
                detectedSection(
                    title: "电话号码",
                    icon: "phone.fill",
                    items: analysis.phones,
                    color: .green
                )
            }
            
            if !analysis.urls.isEmpty && analysis.codeLanguage == nil {
                VStack(alignment: .leading, spacing: Const.space4) {
                    Label("链接", systemImage: "link")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                    
                    ForEach(analysis.urls.prefix(5), id: \.absoluteString) { url in
                        Link(destination: url) {
                            Text(url.absoluteString)
                                .font(.system(size: 11))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    
                    if analysis.urls.count > 5 {
                        Text("还有 \(analysis.urls.count - 5) 个链接...")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            
            if !analysis.ipAddresses.isEmpty {
                detectedSection(
                    title: "IP 地址",
                    icon: "network",
                    items: analysis.ipAddresses,
                    color: .purple
                )
            }
        }
        .overlay(alignment: .topTrailing) {
            if showCopied {
                Text("已复制")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.green)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showCopied)
    }
    
    private var codeViewportHeight: CGFloat {
        standaloneCodeHeight ?? (edgeToEdgeCode ? 246 : 220)
    }

    private var floatingCodeHeaderHeight: CGFloat {
        32
    }

    private var floatingCodeBlurHeight: CGFloat {
        52
    }

    private var floatingCodeTopInset: CGFloat {
        floatingCodeHeaderHeight + 10
    }

    private func codeHeader(language: SmartTextService.CodeLanguage) -> some View {
        HStack {
            Image(systemName: language.icon)
                .foregroundStyle(.purple)
            Text(language.rawValue)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.purple)

            Spacer()

            Button {
                handleCodeCopy()
            } label: {
                Image(systemName: isCodeCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }
    
    private func codeSection(language: SmartTextService.CodeLanguage) -> some View {
        Group {
            if floatingCodeHeader {
                ZStack(alignment: .top) {
                    CodeTextView(
                        text: text,
                        language: language,
                        topInset: floatingCodeTopInset
                    )
                    .frame(height: codeViewportHeight)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.18))
 
                    CodeHeaderBlurOverlay()
                        .frame(maxWidth: .infinity)
                        .frame(height: floatingCodeBlurHeight)
                        .allowsHitTesting(false)
 
                    codeHeader(language: language)
                        .padding(.horizontal, Const.space12)
                        .padding(.top, 9)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .clipShape(RoundedRectangle(cornerRadius: edgeToEdgeCode ? 0 : 6))
            } else {
                VStack(alignment: .leading, spacing: edgeToEdgeCode ? Const.space6 : Const.space8) {
                    codeHeader(language: language)
                        .padding(.top, edgeToEdgeCode ? Const.space8 : 0)
                        .padding(.horizontal, edgeToEdgeCode ? Const.space12 : 0)
                    
                    // Syntax highlighted code (TextKit, non-truncated)
                    CodeTextView(text: text, language: language)
                        .frame(height: codeViewportHeight)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
                        .clipShape(RoundedRectangle(cornerRadius: edgeToEdgeCode ? 0 : 6))
                }
            }
        }
    }
    
    private func detectedSection(title: String, icon: String, items: [String], color: Color) -> some View {
        VStack(alignment: .leading, spacing: Const.space4) {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
            
            ForEach(Array(items.prefix(5).enumerated()), id: \.offset) { _, item in
                HStack {
                    Text(item)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                    
                    Spacer()
                    
                    Button {
                        copyToClipboard(item)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 9))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            
            if items.count > 5 {
                Text("还有 \(items.count - 5) 项...")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func jwtSection(_ jwt: SmartTextService.JWTInfo) -> some View {
        VStack(alignment: .leading, spacing: Const.space8) {
            Label("JWT", systemImage: "key.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)

            jwtBlock(title: "Header", text: jwt.header)
            jwtBlock(title: "Payload", text: jwt.payload)
        }
    }

    private func jwtBlock(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: Const.space4) {
            HStack {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    copyToClipboard(text)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 9))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
            }
            .padding(Const.space6)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
    
    private func handleCodeCopy() {
        copyToClipboard(text, showToast: false)
        withAnimation(.easeInOut(duration: 0.18)) {
            isCodeCopied = true
        }

        codeCopyResetTask?.cancel()
        codeCopyResetTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isCodeCopied = false
                }
            }
        }
    }

    private func copyToClipboard(_ text: String, showToast: Bool = true) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)

        guard showToast else { return }
        showCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            showCopied = false
        }
    }
}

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
        textView.layoutManager?.allowsNonContiguousLayout = true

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

        if let storage = textView.textStorage, storage.length > 0 {
            textView.layoutManager?.removeTemporaryAttribute(
                .foregroundColor,
                forCharacterRange: NSRange(location: 0, length: storage.length)
            )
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

    /// Character range currently on screen plus a margin, clamped to the document.
    private static func visibleCharacterRange(of textView: NSTextView) -> NSRange? {
        guard let layoutManager = textView.layoutManager,
              let container = textView.textContainer,
              let length = textView.textStorage?.length, length > 0 else { return nil }
        let glyphs = layoutManager.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let start = max(0, characters.location - viewportMargin)
        let end = min(length, NSMaxRange(characters) + viewportMargin)
        return end > start ? NSRange(location: start, length: end - start) : nil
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
        guard !missing.isEmpty, let layoutManager = textView.layoutManager else { return }
        for gap in missing.rangeView {
            let gapRange = NSRange(location: gap.lowerBound, length: gap.count)
            applyColors(in: gapRange, coordinator: coordinator) { range, color in
                layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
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

private struct CodeHeaderBlurOverlay: View {
    var body: some View {
        ZStack {
            WithinWindowBlurView(material: .headerView)

            LinearGradient(
                stops: [
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.10), location: 0.0),
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.05), location: 0.42),
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.02), location: 0.72),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0.0),
                    .init(color: .black, location: 0.52),
                    .init(color: .black.opacity(0.40), location: 0.78),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

struct WithinWindowBlurView: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .withinWindow
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = .withinWindow
        nsView.state = .active
        nsView.isEmphasized = true
    }
}

struct CodeFooterBlurOverlay: View {
    var body: some View {
        ZStack {
            WithinWindowBlurView(material: .headerView)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.02), location: 0.28),
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.06), location: 0.58),
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.12), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black.opacity(0.40), location: 0.22),
                    .init(color: .black, location: 0.54),
                    .init(color: .black, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

#Preview {
    VStack {
        SmartContentBadge(analysis: SmartTextService.DetectionResult(
            emails: ["test@example.com"],
            urls: [],
            phones: ["13800138000"],
            codeLanguage: .swift,
            ipAddresses: [],
            hashtags: [],
            mentions: [],
            jwt: nil
        ))
        
        SmartContentDetailView(
            analysis: SmartTextService.DetectionResult(
                emails: ["test@example.com", "hello@world.com"],
                urls: [URL(string: "https://apple.com")!],
                phones: ["13800138000"],
                codeLanguage: .swift,
                ipAddresses: ["192.168.1.1"],
                hashtags: [],
                mentions: [],
                jwt: nil
            ),
            text: "let x = 10\nprint(x)"
        )
    }
    .padding()
}
