// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct QRCodeOverlayContent: View {
    @Bindable var viewModel: QRCodeViewModel
    let onDismiss: () -> Void
    
    private static let maxDisplayURLCharacters: Int = 20
    private static let cardWidth: CGFloat = 320

    private var cardBackground: Color {
        Const.adaptiveColor(
            light: NSColor(white: 0.12, alpha: 0.9),
            dark: NSColor(white: 0.18, alpha: 0.95)
        )
    }
    
    private func displayURLText(for url: URL) -> String {
        let raw = url.absoluteString
        let stripped = raw
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
        guard stripped.count > Self.maxDisplayURLCharacters else { return stripped }
        return String(stripped.prefix(Self.maxDisplayURLCharacters)) + "…"
    }

    var body: some View {
        ZStack {
            FullScreenBlurView()
                .ignoresSafeArea()

            Rectangle()
                .fill(Color.black.opacity(0.25))
                .ignoresSafeArea()
                .onTapGesture {
                    onDismiss()
                }

            VStack(spacing: Const.space12) {
                Text(String(localized: "二维码"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)

                Group {
                    if let image = viewModel.qrImage {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 240, height: 240)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    } else {
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .frame(width: 240, height: 240)
                            .overlay {
                                Text(viewModel.qrErrorMessage ?? String(localized: "生成中..."))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                    }
                }

                if let url = viewModel.url {
                    VStack(spacing: 6) {
                        let titleText = viewModel.pageTitle.isEmpty
                            ? (url.host ?? url.absoluteString)
                            : viewModel.pageTitle
                        Text(titleText)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)

                        if let host = url.host, !host.isEmpty, host != titleText {
                            Text(host)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        }

                        Text(displayURLText(for: url))
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                            .multilineTextAlignment(.center)
                            .deckPanelTooltip(url.absoluteString, placement: .top)
                    }
                }
            }
            .padding(Const.space24)
            .frame(width: Self.cardWidth)
            .background {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(cardBackground)
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            }
            .padding(Const.space24)
            .onTapGesture { }
        }
    }
}
