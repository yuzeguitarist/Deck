// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation

struct LinkPreviewCard: View {
    @Environment(\.colorScheme) var colorScheme

    let item: ClipboardItem
    var contentHeight: CGFloat = Const.cardContentSize

    /// Scale factor for icons relative to default content size.
    private var iconScale: CGFloat {
        contentHeight / Const.cardContentSize
    }
    @State private var favicon: NSImage?
    @State private var heroImage: NSImage?
    @State private var pageTitle: String = ""
    @State private var subtitle: String = ""
    @State private var isLoading: Bool = false
    @State private var loadingTask: Task<Void, Never>?
    @State private var cardIconKind: AppleStreamingMetadataResolver.CardIconKind = .none
    
    private var previewBackgroundColor: Color {
        colorScheme == .light
            ? Color(nsColor: .controlBackgroundColor)
            : Color(nsColor: .controlBackgroundColor).opacity(0.3)
    }

    private var footerOverlayHeight: CGFloat {
        70
    }

    private func resolvedCardIconKind(for url: URL) -> AppleStreamingMetadataResolver.CardIconKind {
        let byURL = AppleStreamingMetadataResolver.classifyForCardIcon(url: url)
        if byURL != .none {
            return byURL
        }
        return cardIconKind
    }

    private func applePlaceholderSymbol(for kind: AppleStreamingMetadataResolver.CardIconKind) -> String {
        switch kind {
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

    private static func detailsLine(publishedAt: Date?, duration: TimeInterval?) -> String? {
        var parts: [String] = []
        if let duration, duration > 0,
           let str = durationFormatter.string(from: duration), !str.isEmpty {
            parts.append(str)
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
            ZStack(alignment: .bottomLeading) {
                previewVisualArea(url: url)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: previewBackgroundColor.opacity(0.65), location: 0.35),
                        .init(color: previewBackgroundColor.opacity(0.95), location: 0.72),
                        .init(color: previewBackgroundColor, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                    .frame(maxWidth: .infinity)
                    .frame(height: footerOverlayHeight)
                    .allowsHitTesting(false)

                footerText(url: url)
            }
            .frame(height: contentHeight)
            .background(previewBackgroundColor)
            .clipped()
            .onAppear {
                if !isLoading, loadingTask == nil, favicon == nil, heroImage == nil {
                    loadContent(from: url)
                }
            }
            .onDisappear {
                loadingTask?.cancel()
                loadingTask = nil
                // Ensure the card can retry when it re-appears (avoid getting stuck in a cancelled loading state).
                isLoading = false
            }
        }
    }

    private func footerText(url: URL) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !pageTitle.isEmpty {
                Text(pageTitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Text(subtitle.isEmpty ? (url.host ?? url.absoluteString) : subtitle)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 48)
    }

    @ViewBuilder
    private func previewVisualArea(url: URL) -> some View {
        let kind = resolvedCardIconKind(for: url)
        let scaledSmall = 42 * iconScale
        let scaledLarge = 52 * iconScale
        if kind != .none {
            ZStack {
                if let heroImage = heroImage {
                    if let glow = Self.softGlowBackdrop(from: heroImage) {
                        Image(decorative: glow, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .opacity(0.65)
                            .clipped()
                    }

                    Image(nsImage: heroImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else if let favicon = favicon {
                    Image(nsImage: favicon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: scaledLarge, height: scaledLarge)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Image(systemName: applePlaceholderSymbol(for: kind))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: scaledSmall, height: scaledSmall)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: contentHeight - 48)
            .background(previewBackgroundColor)
            .clipped()
        } else {
            HStack(alignment: .center) {
                if let heroImage = heroImage {
                    Image(nsImage: heroImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: scaledSmall, height: scaledSmall)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else if let favicon = favicon {
                    Image(nsImage: favicon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: scaledLarge, height: scaledLarge)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: scaledSmall, height: scaledSmall)
                } else {
                    Image(systemName: "globe")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: scaledSmall, height: scaledSmall)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: contentHeight - 48)
            .background(previewBackgroundColor)
        }
    }

    private static func softGlowBackdrop(from image: NSImage) -> CGImage? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = 24
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: side,
                  height: side,
                  bitsPerComponent: 8,
                  bytesPerRow: side * 4,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()
    }

    private func loadContent(from url: URL) {
        guard !isLoading else { return }
        loadingTask?.cancel()
        pageTitle = url.host ?? url.absoluteString
        subtitle = url.host ?? url.absoluteString
        cardIconKind = AppleStreamingMetadataResolver.classifyForCardIcon(url: url)
        isLoading = true

        loadingTask = Task(priority: .utility) {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let wantsArtwork = AppleStreamingMetadataResolver.isCandidateURL(url)
            let metadata = await LinkMetadataService.shared.metadata(for: url, includeImage: wantsArtwork)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if let title = metadata.title, !title.isEmpty {
                    pageTitle = title
                }
                favicon = metadata.favicon
                heroImage = metadata.heroImage
                let baseSubtitle: String = {
                    if let raw = metadata.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                        return raw
                    }
                    if let provider = metadata.providerName, !provider.isEmpty {
                        return provider
                    }
                    return url.host ?? url.absoluteString
                }()
                if let details = Self.detailsLine(publishedAt: metadata.publishedAt, duration: metadata.duration) {
                    subtitle = baseSubtitle + " · " + details
                } else {
                    subtitle = baseSubtitle
                }
                let resolvedKind: AppleStreamingMetadataResolver.CardIconKind = {
                    let byURL = AppleStreamingMetadataResolver.classifyForCardIcon(url: url)
                    if byURL != .none { return byURL }
                    if let provider = metadata.providerName?.lowercased() {
                        if provider.contains("podcast") { return .podcast }
                        if provider.contains("music") { return .appleMusicSong }
                    }
                    return .none
                }()
                cardIconKind = resolvedKind
                isLoading = false
            }
        }
    }
}
