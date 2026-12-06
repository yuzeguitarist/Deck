// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

extension PreviewWindowContent {
    @ViewBuilder
    func infoBarContent(background: Bool) -> some View {
        HStack(spacing: Const.space8) {
            if !item.appPath.isEmpty {
                Image(nsImage: IconCache.shared.icon(forFile: item.appPath))
                    .resizable()
                    .frame(width: 16, height: 16)
            }

            Text(item.appName.isEmpty ? "未知" : item.appName)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)

            Spacer()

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

            if isEdgeToEdgeMarkdownPreview {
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

            if usesPDFFooterOverlayLayout {
                pdfScaleControls
            }

            Text(item.timestamp.formattedDate())
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, Const.space12)
        .frame(height: PreviewChromeMetrics.infoBarHeight)
        .background(background ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.clear))
    }

    var regularInfoBar: some View {
        infoBarContent(background: true)
    }

    var overlayInfoBar: some View {
        infoBarContent(background: false)
    }

    var pdfScaleControls: some View {
        HStack(spacing: Const.space4) {
            Button {
                pdfScaleMultiplier = max(0.5, pdfScaleMultiplier - 0.25)
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(.system(size: 12))
            }
            .buttonStyle(PreviewInfoActionButtonStyle())
            .disabled(pdfScaleMultiplier <= 0.5)

            Text("\(Int(pdfScaleMultiplier * 100))%")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 38)

            Button {
                pdfScaleMultiplier = min(3.0, pdfScaleMultiplier + 0.25)
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 12))
            }
            .buttonStyle(PreviewInfoActionButtonStyle())
            .disabled(pdfScaleMultiplier >= 3.0)

            Button {
                pdfScaleMultiplier = 1.0
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 12))
            }
            .buttonStyle(PreviewInfoActionButtonStyle())
            .disabled(pdfScaleMultiplier == 1.0)
        }
        .foregroundStyle(.secondary)
    }
}
