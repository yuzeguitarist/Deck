// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

struct URLPreviewContent: View {
    let item: ClipboardItem

    @State private var favicon: NSImage?
    @State private var heroImage: NSImage?
    @State private var softBackdropCG: CGImage?
    @State private var pageTitle: String = ""
    @State private var summaryText: String = ""
    @State private var detailsText: String = ""
    @State private var isLoading = false
    @State private var loadingTask: Task<Void, Never>?

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = [.dropLeading]
        return formatter
    }()

    private static let publishedDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private static func makeSoftBackdrop(from image: NSImage?) -> CGImage? {
        guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let dim = 24
        guard let ctx = CGContext(
            data: nil,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: dim, height: dim))
        return ctx.makeImage()
    }

    private static func detailsLine(publishedAt: Date?, duration: TimeInterval?) -> String? {
        var parts: [String] = []
        if let duration, duration > 0 {
            if let str = durationFormatter.string(from: duration), !str.isEmpty {
                parts.append(str)
            }
        }
        if let publishedAt {
            let str = publishedDateFormatter.string(from: publishedAt)
            if !str.isEmpty {
                parts.append(str)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        if let url = item.url {
            VStack(alignment: .center, spacing: Const.space12) {
                topPreviewVisual(url: url)

                VStack(spacing: Const.space4) {
                    Text(pageTitle.isEmpty ? (url.host ?? url.absoluteString) : pageTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)

                    if !summaryText.isEmpty {
                        Text(summaryText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let host = url.host, !host.isEmpty {
                        Text(host)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if !detailsText.isEmpty {
                        Text(detailsText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Text(url.absoluteString)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .onAppear {
                loadPreview(for: url)
            }
            .onDisappear {
                loadingTask?.cancel()
                loadingTask = nil
                favicon = nil
                heroImage = nil
                softBackdropCG = nil
            }
        }
    }

    @ViewBuilder
    private func topPreviewVisual(url: URL) -> some View {
        if AppleStreamingMetadataResolver.isCandidateURL(url) {
            ZStack {
                if let heroImage = heroImage {
                    if let softBackdropCG {
                        Image(decorative: softBackdropCG, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .scaleEffect(1.16)
                            .opacity(0.92)
                            .clipped()
                    }

                    GeometryReader { proxy in
                        let side = min(proxy.size.width, proxy.size.height)
                        Image(nsImage: heroImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: side, height: side)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                    }
                } else if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                        Image(systemName: placeholderSymbol(for: url))
                            .font(.system(size: 34, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 96, height: 96)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 170)
            .clipped()
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                Group {
                    if let heroImage = heroImage {
                        Image(nsImage: heroImage)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 40, height: 40)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else if let favicon = favicon {
                        Image(nsImage: favicon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 72, height: 72)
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
            return "globe"
        }
    }

    private func loadPreview(for url: URL) {
        loadingTask?.cancel()
        isLoading = false
        pageTitle = url.host ?? url.absoluteString
        favicon = nil
        heroImage = nil
        softBackdropCG = nil
        summaryText = ""
        detailsText = ""
        guard DeckUserDefaults.enableLinkPreview else { return }
        guard !isLoading else { return }
        isLoading = true

        loadingTask = Task {
            let wantsArtwork = AppleStreamingMetadataResolver.isCandidateURL(url)
            let metadata = await LinkMetadataService.shared.metadata(for: url, includeImage: wantsArtwork)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if let title = metadata.title, !title.isEmpty {
                    pageTitle = title
                }
                favicon = metadata.favicon
                heroImage = metadata.heroImage
                softBackdropCG = wantsArtwork ? Self.makeSoftBackdrop(from: metadata.heroImage) : nil
                if let summary = metadata.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                    summaryText = summary
                } else if let provider = metadata.providerName, !provider.isEmpty {
                    summaryText = provider
                }
                if let details = Self.detailsLine(publishedAt: metadata.publishedAt, duration: metadata.duration) {
                    detailsText = details
                }
                isLoading = false
            }
        }
    }
}
