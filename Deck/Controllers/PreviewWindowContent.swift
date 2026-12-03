// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct PreviewWindowContent: View {
    let item: ClipboardItem
    let heightMode: PreviewWindowHeight
    @State var linkSourceURLForFooter: URL?
    @State var linkResolvedAppleStreamingStyle: Bool = false
    @State var smartState = SmartContentState()
    @State var didCopyMarkdownPlainText: Bool = false
    @State var markdownCopyResetTask: Task<Void, Never>?
    @State var pdfScaleMultiplier: CGFloat = 1.0
    @AppStorage(PrefKey.instantCalculation.rawValue) var instantCalculationEnabled = DeckUserDefaults.instantCalculation

    var smartTaskID: SmartAnalysisTaskKey {
        item.smartAnalysisTaskKey(instantCalculationEnabled: instantCalculationEnabled)
    }

    var canUseSmartAnalysis: Bool {
        switch item.itemType {
        case .text, .richText, .code:
            return true
        default:
            return false
        }
    }

    var imageOCRTextForCopy: String? {
        guard item.itemType == .image || item.isFileURLImage else { return nil }
        let trimmed = item.ocrTextForImage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var standaloneCodeViewportHeight: CGFloat {
        heightMode.contentHeight + PreviewChromeMetrics.infoBarHeight
    }

    var standaloneCodeFooterOverlayHeight: CGFloat {
        PreviewChromeMetrics.infoBarHeight + 22
    }

    var edgeToEdgeTextViewportHeight: CGFloat {
        heightMode.contentHeight + PreviewChromeMetrics.infoBarHeight
    }

    var edgeToEdgeTextFooterOverlayHeight: CGFloat {
        PreviewChromeMetrics.infoBarHeight + 22
    }

    var edgeToEdgeMarkdownViewportHeight: CGFloat {
        heightMode.contentHeight + PreviewChromeMetrics.infoBarHeight
    }

    var edgeToEdgeMarkdownFooterOverlayHeight: CGFloat {
        PreviewChromeMetrics.infoBarHeight + 22
    }

    var linkFooterOverlayHeight: CGFloat {
        PreviewChromeMetrics.infoBarHeight + 22
    }

    var pdfFooterOverlayHeight: CGFloat {
        PreviewChromeMetrics.infoBarHeight
    }

    var isEdgeToEdgeTextPreview: Bool {
        (isPlainTextPreview || isLaTeXTextPreview) && smartState.calculationResult == nil
    }

    var isEdgeToEdgeMarkdownPreview: Bool {
        !item.isMissingFile && (item.isMarkdownFile || isMarkdownText)
    }

    var usesOverlayFooterLayout: Bool {
        isStandaloneCodePreview || isEdgeToEdgeTextPreview || isEdgeToEdgeMarkdownPreview
    }

    var overlayFooterHeight: CGFloat {
        if isStandaloneCodePreview {
            return standaloneCodeFooterOverlayHeight
        }
        if isEdgeToEdgeMarkdownPreview {
            return edgeToEdgeMarkdownFooterOverlayHeight
        }
        return edgeToEdgeTextFooterOverlayHeight
    }

    var overlayViewportHeight: CGFloat {
        if isStandaloneCodePreview {
            return standaloneCodeViewportHeight
        }
        if isEdgeToEdgeMarkdownPreview {
            return edgeToEdgeMarkdownViewportHeight
        }
        return edgeToEdgeTextViewportHeight
    }

    var usesMediaFooterOverlayLayout: Bool {
        !item.isMissingFile && (item.itemType == .image || item.isFileURLImage)
    }

    var usesPDFFooterOverlayLayout: Bool {
        !item.isMissingFile && item.isPDF
    }

    var usesLinkFooterOverlayLayout: Bool {
        !item.isMissingFile && item.itemType == .url
    }

    var body: some View {
        Group {
            if usesOverlayFooterLayout {
                ZStack(alignment: .bottom) {
                    contentBodyView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                    CodeFooterBlurOverlay()
                        .frame(maxWidth: .infinity)
                        .frame(height: overlayFooterHeight)
                        .allowsHitTesting(false)

                    overlayInfoBar
                }
                .frame(height: overlayViewportHeight)
            } else if usesPDFFooterOverlayLayout {
                ZStack(alignment: .bottom) {
                    contentBodyView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                    PDFPreviewFooterBlurOverlay()
                        .frame(maxWidth: .infinity)
                        .frame(height: pdfFooterOverlayHeight)
                        .allowsHitTesting(false)

                    overlayInfoBar
                }
                .frame(height: heightMode.contentHeight + PreviewChromeMetrics.infoBarHeight)
            } else if usesMediaFooterOverlayLayout {
                VStack(spacing: 0) {
                    contentBodyView()

                    regularInfoBar
                }
            } else if usesLinkFooterOverlayLayout {
                ZStack(alignment: .bottom) {
                    contentBodyView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                    CodeFooterBlurOverlay()
                        .frame(maxWidth: .infinity)
                        .frame(height: linkFooterOverlayHeight)
                        .allowsHitTesting(false)

                    overlayInfoBar
                }
                .frame(height: heightMode.contentHeight + PreviewChromeMetrics.infoBarHeight)
            } else {
                VStack(spacing: 0) {
                    contentBodyView()

                    regularInfoBar
                }
            }
        }
        .frame(width: heightMode.contentWidth)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.3), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(20)
        .onChange(of: item.uniqueId) { _, _ in
            linkSourceURLForFooter = nil
            linkResolvedAppleStreamingStyle = false
            smartState = SmartContentState()
            didCopyMarkdownPlainText = false
            pdfScaleMultiplier = 1.0
            markdownCopyResetTask?.cancel()
            markdownCopyResetTask = nil
        }
        .task(id: item.uniqueId) {
            if !item.isMissingFile, item.isFileMissingOnDisk() {
                await MainActor.run {
                    DeckDataStore.shared.markMissingFileItem(item)
                }
            }
        }
        .task(id: smartTaskID) {
            await loadSmartStateIfNeeded()
        }
    }

}
