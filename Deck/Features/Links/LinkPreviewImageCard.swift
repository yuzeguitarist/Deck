// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation

struct LinkPreviewImageCard: View {
    let metadata: LinkMetadata
    let size: CGSize

    private static let imageDownshift: CGFloat = 12
    private static let minImageHeightRatio: CGFloat = 0.48
    private static let defaultImageHeightRatio: CGFloat = 0.56
    private static let minTextHeightWithSummary: CGFloat = 112
    private static let minTextHeightWithoutSummary: CGFloat = 92

    private var titleText: String {
        metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? metadata.title ?? ""
            : metadata.host
    }

    private var summaryText: String? {
        let summary = metadata.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let desc = metadata.contentDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !desc.isEmpty {
            if summary.isEmpty {
                return desc
            }
            return summary + "\n" + desc
        }
        return summary.isEmpty ? nil : summary
    }

    private var detailsText: String? {
        var parts: [String] = []
        if let duration = metadata.duration, duration > 0 {
            let formatter = DateComponentsFormatter()
            formatter.allowedUnits = [.hour, .minute, .second]
            formatter.unitsStyle = .abbreviated
            formatter.zeroFormattingBehavior = [.dropLeading]
            if let str = formatter.string(from: duration), !str.isEmpty {
                parts.append(str)
            }
        }
        if let publishedAt = metadata.publishedAt {
            let formatter = DateFormatter()
            formatter.locale = .current
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            let str = formatter.string(from: publishedAt)
            if !str.isEmpty {
                parts.append(str)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var minimumTextHeight: CGFloat {
        summaryText == nil ? Self.minTextHeightWithoutSummary : Self.minTextHeightWithSummary
    }

    private func resolvedImageHeight() -> CGFloat {
        let maxImageHeight = max(0, size.height - minimumTextHeight - Self.imageDownshift)
        let minImageHeight = min(maxImageHeight, size.height * Self.minImageHeightRatio)
        let fallbackHeight = min(maxImageHeight, size.height * Self.defaultImageHeightRatio)

        guard let image = metadata.heroImage,
              image.size.width > 0,
              image.size.height > 0 else {
            return max(minImageHeight, fallbackHeight)
        }

        let aspectRatio = image.size.width / image.size.height
        let idealHeight = size.width / aspectRatio
        return min(maxImageHeight, max(minImageHeight, idealHeight))
    }

    var body: some View {
        let imageContentHeight = resolvedImageHeight()
        let imageHeight = imageContentHeight + Self.imageDownshift
        let textHeight = max(0, size.height - imageHeight)

        VStack(spacing: 0) {
            ZStack {
                if let image = metadata.heroImage {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: imageHeight)
                        .clipped()
                        .blur(radius: 12)
                        .opacity(0.6)

                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size.width, height: imageContentHeight)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                } else {
                    LinearGradient(
                        colors: [
                            Color(nsColor: .controlBackgroundColor).opacity(0.9),
                            Color(nsColor: .windowBackgroundColor).opacity(0.9)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "link")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Color.black.opacity(0.35))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: imageHeight)
            .clipped()

            VStack(alignment: .leading, spacing: 6) {
                Spacer(minLength: 12)
                Text(titleText)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .lineLimit(2)

                if let summaryText {
                    Text(summaryText)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.black.opacity(0.65))
                        .lineLimit(3)
                }

                HStack(spacing: 6) {
                    if let symbol = metadata.providerSymbolName {
                        Image(systemName: symbol)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.black.opacity(0.45))
                    } else if let favicon = metadata.favicon {
                        Image(nsImage: favicon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 14, height: 14)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.black.opacity(0.4))
                    }

                    let base = metadata.providerName ?? metadata.host
                    Text(detailsText.map { base + " · " + $0 } ?? base)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.black.opacity(0.5))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, minHeight: textHeight, maxHeight: textHeight, alignment: .bottomLeading)
            .background(Color.white)
        }
        .frame(width: size.width, height: size.height)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.black.opacity(0.08), lineWidth: 1)
        )
    }
}

enum LinkPreviewImageRenderer {
    static func render(metadata: LinkMetadata, size: CGSize) -> NSImage? {
        let view = LinkPreviewImageCard(metadata: metadata, size: size)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2.0
        return renderer.nsImage
    }

    static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

#Preview {
    LinkPreviewCard(
        item: ClipboardItem(
            pasteboardType: .string,
            data: "https://www.apple.com".data(using: .utf8)!,
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "/Applications/Safari.app",
            appName: "Safari",
            searchText: "https://www.apple.com",
            contentLength: 22,
            tagId: -1
        )
    )
    .frame(width: Const.cardSize, height: Const.cardContentSize)
    .padding()
}
