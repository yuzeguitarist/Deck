// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct PreviewWindowContent: View {
    let item: ClipboardItem
    let heightMode: PreviewWindowHeight
    @State var linkSourceURLForFooter: URL?
    @State var linkResolvedAppleStreamingStyle: Bool = false
    @State var didCopyMarkdownPlainText: Bool = false
    @State var markdownCopyResetTask: Task<Void, Never>?
    @State var pdfScaleMultiplier: CGFloat = 1.0
    @State var shownFile: (itemID: String, index: Int)?
    @State var barLook = PreviewBarLook()
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(PrefKey.instantCalculation.rawValue, store: DeckUserDefaults.storage) var instantCalculationEnabled = DeckUserDefaults.instantCalculation

    /// Known before the first frame, so a preview never shows the plain text first and another view of it
    /// a moment later.
    var smartState: SmartContentState {
        guard canUseSmartAnalysis else { return SmartContentState() }
        _ = instantCalculationEnabled
        let known = SmartContentCache.immediateAnalysis(for: item)
        var state = SmartContentState()
        state.analysis = known.analysis
        state.isMarkdown = known.isMarkdown
        state.containsLaTeX = known.containsLaTeX
        state.calculationResult = known.calculationResult
        return state
    }

    var canUseSmartAnalysis: Bool {
        switch item.itemType {
        case .text, .richText, .code:
            return true
        default:
            return false
        }
    }

    /// The content reaches below the bar.
    var overlayViewportHeight: CGFloat {
        heightMode.contentHeight + PreviewChromeMetrics.infoBarHeight
    }

    /// The files to choose from. The picture of a single one is that of the clip, which the card has at once.
    var files: [String] {
        guard !item.isMissingFile, item.pasteboardType == .fileURL else { return [] }
        let paths = item.normalizedFilePaths.filter { !$0.isEmpty }
        return item.itemType == .file || paths.count > 1 ? paths : []
    }

    var shownFileIndex: Int {
        shownFile.flatMap { $0.itemID == item.uniqueId ? $0.index : nil } ?? 0
    }

    var shownPath: String? {
        files[safe: shownFileIndex]
    }

    var isMarkdownPreview: Bool {
        shownPath.map(FilePreviewRules.isMarkdown) ?? smartState.isMarkdown
    }

    /// What was recognized in the text. Markdown shows it in its place.
    var recognizedValues: [RecognizedValue] {
        guard canUseSmartAnalysis, !smartState.isMarkdown else { return [] }
        return RecognizedValue.all(in: smartState.analysis, result: smartState.calculationResult?.formattedResult)
    }

    /// The value that the text consists of.
    var soleValue: RecognizedValue? {
        recognizedValues.first { $0.isAll(of: item.searchText) }
    }

    var isPDFPreview: Bool {
        shownPath.map(FilePreviewRules.isPDF) ?? false
    }

    /// Whether the content goes on below the bar at the bottom, blurred.
    var scrollsBelowBar: Bool {
        if item.isMissingFile { return false }
        return isMarkdownPreview || isPDFPreview || item.itemType == .url || (canUseSmartAnalysis && !item.isFigmaClipboard && soleValue == nil)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .bottom) {
                    if scrollsBelowBar {
                        ProgressiveBlur(edge: .bottom)
                            .frame(height: PreviewChromeMetrics.footerHeight)
                    }
                }

            infoBar
                .environment(\.colorScheme, barLook.bottom.map { $0 ? .dark : .light } ?? colorScheme)
        }
        .frame(height: overlayViewportHeight)
        .overlay(alignment: .top) {
            if files.count > 1 {
                FileSwitcher(paths: files, index: shownFileIndex) { shownFile = (item.uniqueId, $0) }
                    .id(item.uniqueId)
                    .environment(\.colorScheme, barLook.top.map { $0 ? .dark : .light } ?? colorScheme)
            }
        }
        .frame(width: heightMode.contentWidth)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: PreviewChromeMetrics.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: PreviewChromeMetrics.cornerRadius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .padding(20)
        .onChange(of: item.uniqueId) { _, _ in
            linkSourceURLForFooter = nil
            linkResolvedAppleStreamingStyle = false
            didCopyMarkdownPlainText = false
            pdfScaleMultiplier = 1.0
            markdownCopyResetTask?.cancel()
            markdownCopyResetTask = nil
        }
        .task(id: item.uniqueId) {
            var isMissing = item.isMissingFile
            if !isMissing { isMissing = await item.isMissingOnDisk() }
            guard isMissing, !Task.isCancelled else { return }
            DeckDataStore.shared.markMissingFileItem(item)
        }
    }

}
