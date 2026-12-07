// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct LinkPreviewTopVisual: View {
    let url: URL
    let isAppleStreamingPreview: Bool
    let heroImage: NSImage?
    let favicon: NSImage?
    let isLoading: Bool
    let providerSymbolName: String?

    var body: some View {
        if isAppleStreamingPreview {
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height) * 0.90
                ZStack {
                    if let heroImage = heroImage {
                        Image(nsImage: heroImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: side, height: side)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                    } else if isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: placeholderSymbol(for: url))
                            .font(.system(size: 34, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 156)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                Group {
                    if let heroImage = heroImage {
                        Image(nsImage: heroImage)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 56, height: 56)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else if let favicon = favicon {
                        Image(nsImage: favicon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 108, height: 108)
        }
    }

    private func placeholderSymbol(for url: URL) -> String {
        switch AppleStreamingMetadataResolver.classifyForCardIcon(url: url) {
        case .podcast:
            return "dot.radiowaves.left.and.right"
        case .appleMusicSong:
            return "music.note"
        case .appleMusicAlbum:
            return "music.note.list"
        case .none:
            if let providerSymbolName, !providerSymbolName.isEmpty {
                return providerSymbolName
            }
            return "globe"
        }
    }
}
