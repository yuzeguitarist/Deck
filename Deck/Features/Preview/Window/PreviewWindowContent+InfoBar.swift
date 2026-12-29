// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

extension PreviewWindowContent {
    var infoBar: some View {
        HStack(spacing: Const.space8) {
            if !item.appPath.isEmpty {
                Image(nsImage: IconCache.shared.icon(forFile: item.appPath))
                    .resizable()
                    .frame(width: PreviewChromeMetrics.iconSize, height: PreviewChromeMetrics.iconSize)
            }

            Text(item.appName.isEmpty ? NSLocalizedString("未知", comment: "Unknown source app") : item.appName)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)

            // What was recognized takes the end of the bar.
            let values = soleValue == nil ? recognizedValues : []
            if values.isEmpty { Spacer() } else { date }

            if let anchor = item.sourceAnchor, anchor.canOpen {
                Button {
                    MainWindowController.shared.setPresented(false, animated: true) {
                        IDEAnchorService.shared.open(anchor: anchor)
                    }
                } label: {
                    Label("在 IDE 中打开", systemImage: "chevron.left.forwardslash.chevron.right")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(PreviewInfoActionButtonStyle())
                .deckPanelTooltip(anchor.locationDescription, placement: .top)
            }

            if isMarkdownPreview {
                Button {
                    copyMarkdownPlainText()
                } label: {
                    Label {
                        Text("拷贝纯文本")
                    } icon: {
                        Image(systemName: didCopyMarkdownPlainText ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(PreviewInfoActionButtonStyle())
                .deckPanelTooltip(String(localized: "将 Markdown 内容转成纯文本后复制"), placement: .top)
            }

            if item.itemType == .url,
               let url = item.url,
               QRCodeViewModel.shouldOfferQRCode(for: url) {
                Button {
                    QRCodeWindowController.shared.show(url: url, relativeTo: MainWindowController.shared.window)
                } label: {
                    HStack(spacing: Const.space4) {
                        Text(String(localized: "显示二维码"))

                        Image(systemName: "qrcode")
                    }
                    .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(PreviewInfoActionButtonStyle())
                .deckPanelTooltip(String(localized: "显示二维码"), placement: .top)
            }

            if item.itemType == .url, let linkSourceURLForFooter {
                Button {
                    NSWorkspace.shared.open(linkSourceURLForFooter)
                } label: {
                    Label("打开 RSS", systemImage: "dot.radiowaves.left.and.right")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(PreviewInfoActionButtonStyle())
            }

            if item.hasOCRTextForImage {
                Button {
                    guard let ocrText = item.ocrTextForImage else { return }
                    copyOCRTextToClipboard(ocrText)
                } label: {
                    HStack(spacing: Const.space4) {
                        Text(String(localized: "复制 OCR 文本"))

                        Image(systemName: "text.viewfinder")
                    }
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                }
                .buttonStyle(PreviewInfoActionButtonStyle())
                .deckPanelTooltip(String(localized: "复制 OCR 文本"), placement: .top)
            }

            if item.itemType == .image {
                Text(formatSize(item.contentLength))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if isPDFPreview {
                PreviewZoomControl(scale: pdfScaleMultiplier, range: 0.5...3, height: PreviewChromeMetrics.actionHeight) {
                    pdfScaleMultiplier = $0
                }
            }

            if values.isEmpty {
                date
                    .padding(.trailing, PreviewChromeMetrics.iconInset)
            } else {
                RecognizedValueRow(values: values, copy: copyText)
            }
        }
        .padding(.leading, PreviewChromeMetrics.iconInset)
        .frame(height: PreviewChromeMetrics.infoBarHeight)
    }

    private var date: some View {
        Text(item.timestamp.formattedDate())
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
    }
}
