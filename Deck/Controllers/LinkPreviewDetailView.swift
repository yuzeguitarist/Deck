// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct LinkPreviewDetailView: View {
    let url: URL
    @Binding var sourceURLForFooter: URL?
    @Binding var resolvedAppleStreamingStyle: Bool

    @State private var favicon: NSImage?
    @State private var heroImage: NSImage?
    @State private var pageTitle: String = ""
    @State private var summaryText: String = ""
    @State private var detailsText: String = ""
    @State private var descriptionText: String = ""
    @State private var isLoading = false
    @State private var loadingTask: Task<Void, Never>?
    @State private var currentURLString: String = ""

    // `apple.co` short links are used broadly. Only apply the Apple Music/Podcasts special style
    // after we have resolved metadata confirming it is actually Apple streaming content.
    @State private var providerSymbolName: String?

    private static let toneContext = CIContext(options: nil)
    /// Brightness detection for the same `NSImage` is costly; results are cached by TIFF data.
    private static let adaptiveToneCache: NSCache<NSData, NSNumber> = {
        let cache = NSCache<NSData, NSNumber>()
        cache.countLimit = 80
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()
    private static let maxLinkTitleCharacters = 180
    private static let maxLinkSummaryCharacters = 160
    private static let maxLinkDescriptionCharacters = 900
    private static let maxDisplayedURLCharacters = 180
    private static let maxLinkPreviewUnbrokenRunCharacters = 96

    private static func isAppleStreamingProvider(providerName: String?, providerSymbolName: String?) -> Bool {
        let symbol = providerSymbolName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if symbol == "music.note" || symbol == "dot.radiowaves.left.and.right" {
            return true
        }

        let name = providerName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if name.contains("apple music") || name.contains("apple podcasts") {
            return true
        }

        return false
    }

    private static func detailsLine(publishedAt: Date?, duration: TimeInterval?) -> String? {
        var parts: [String] = []
        if let duration, duration > 0 {
            let formatter = DateComponentsFormatter()
            formatter.allowedUnits = [.hour, .minute, .second]
            formatter.unitsStyle = .abbreviated
            formatter.zeroFormattingBehavior = [.dropLeading]
            if let str = formatter.string(from: duration), !str.isEmpty {
                parts.append(str)
            }
        }
        if let publishedAt {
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

    private var isAppleStreamingPreview: Bool {
        if url.host?.lowercased() == "apple.co" {
            return resolvedAppleStreamingStyle
        }
        return AppleStreamingMetadataResolver.isCandidateURL(url)
    }

    @State private var appleUseDarkText: Bool = false

    private var adaptivePrimaryTextColor: Color {
        guard isAppleStreamingPreview else { return .primary }
        return appleUseDarkText ? Color.black.opacity(0.84) : Color.white.opacity(0.96)
    }

    private var adaptiveSecondaryTextColor: Color {
        guard isAppleStreamingPreview else { return .secondary }
        return appleUseDarkText ? Color.black.opacity(0.68) : Color.white.opacity(0.86)
    }

    private static func prefersDarkText(for image: NSImage) -> Bool {
        guard let tiff = image.tiffRepresentation else { return false }
        let key = tiff as NSData
        if let cached = adaptiveToneCache.object(forKey: key) {
            return cached.boolValue
        }
        let value = prefersDarkTextFromTIFF(tiff)
        adaptiveToneCache.setObject(NSNumber(value: value), forKey: key)
        return value
    }

    private static func prefersDarkTextFromTIFF(_ tiff: Data) -> Bool {
        guard let ciImage = CIImage(data: tiff) else {
            return false
        }

        let extent = ciImage.extent
        guard !extent.isEmpty,
              let filter = CIFilter(name: "CIAreaAverage") else {
            return false
        }

        filter.setValue(ciImage, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return false }

        var rgba = [UInt8](repeating: 0, count: 4)
        Self.toneContext.render(
            output,
            toBitmap: &rgba,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        let r = CGFloat(rgba[0]) / 255.0
        let g = CGFloat(rgba[1]) / 255.0
        let b = CGFloat(rgba[2]) / 255.0
        let luminance = (0.2126 * r) + (0.7152 * g) + (0.0722 * b)
        return luminance > 0.58
    }

    private func refreshAdaptiveTextTone(with image: NSImage?) {
        guard isAppleStreamingPreview, let image else {
            appleUseDarkText = false
            return
        }
        appleUseDarkText = Self.prefersDarkText(for: image)
    }

    private var displayedURLText: String {
        Self.middleTruncated(
            url.absoluteString,
            maxCharacters: isAppleStreamingPreview ? 50 : Self.maxDisplayedURLCharacters,
            headCharacters: isAppleStreamingPreview ? 42 : 116,
            tailCharacters: isAppleStreamingPreview ? 4 : 48
        )
    }

    var body: some View {
        VStack(alignment: .center, spacing: isAppleStreamingPreview ? Const.space8 : Const.space12) {
            LinkPreviewTopVisual(
                url: url,
                isAppleStreamingPreview: isAppleStreamingPreview,
                heroImage: heroImage,
                favicon: favicon,
                isLoading: isLoading,
                providerSymbolName: providerSymbolName
            )

            VStack(spacing: Const.space4) {
                let rawTitleText = pageTitle.isEmpty ? (url.host ?? url.absoluteString) : pageTitle
                let titleText = Self.displaySafeMetadataText(
                    rawTitleText,
                    maxCharacters: Self.maxLinkTitleCharacters
                )
                Text(titleText)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(adaptivePrimaryTextColor)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)

                if !summaryText.isEmpty {
                    Text(Self.displaySafeMetadataText(summaryText, maxCharacters: Self.maxLinkSummaryCharacters))
                        .font(.system(size: 11))
                        .foregroundStyle(adaptiveSecondaryTextColor)
                        .lineLimit(1)
                } else if let host = url.host, !host.isEmpty, host != rawTitleText {
                    Text(Self.displaySafeMetadataText(host, maxCharacters: Self.maxLinkSummaryCharacters))
                        .font(.system(size: 11))
                        .foregroundStyle(adaptiveSecondaryTextColor)
                        .lineLimit(1)
                }

                if !detailsText.isEmpty {
                    Text(detailsText)
                        .font(.system(size: 11))
                        .foregroundStyle(adaptiveSecondaryTextColor)
                        .lineLimit(1)
                }
            }

            Button {
                NSWorkspace.shared.open(url)
            } label: {
                Text(displayedURLText)
                    .font(.system(size: 11))
                    .foregroundStyle(adaptiveSecondaryTextColor)
                    .lineLimit(isAppleStreamingPreview ? 1 : 2)
                    .multilineTextAlignment(.center)
            }
            .buttonStyle(.plain)

            if !descriptionText.isEmpty {
                Text(Self.displaySafeMetadataText(descriptionText, maxCharacters: Self.maxLinkDescriptionCharacters))
                    .font(.system(size: 12))
                    .foregroundStyle(adaptiveSecondaryTextColor)
                    .lineLimit(8)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.horizontal, Const.space16)
            }

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, isAppleStreamingPreview ? 0 : Const.space16)
        .background {
            if isAppleStreamingPreview {
                appleBlurBackground
            }
        }
        .clipped()
        .onAppear {
            loadPreview(for: url)
        }
        .onChange(of: url) { _, newValue in
            loadPreview(for: newValue)
        }
        .onDisappear {
            loadingTask?.cancel()
            loadingTask = nil
            isLoading = false
        }
    }

    @ViewBuilder
    private var appleBlurBackground: some View {
        ZStack {
            Color(nsColor: .controlBackgroundColor).opacity(0.62)

            if let heroImage = heroImage {
                Image(nsImage: heroImage)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blur(radius: 48)
                    .scaleEffect(1.45)
                    .saturation(1.2)
                    .overlay(
                        Rectangle().fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.24),
                                    Color.white.opacity(0.18)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    )
            }
        }
        .clipped()
    }

    private func loadPreview(for url: URL) {
        loadingTask?.cancel()
        loadingTask = nil
        isLoading = false

        let urlString = url.absoluteString
        currentURLString = urlString
        pageTitle = Self.displaySafeMetadataText(
            url.host ?? url.absoluteString,
            maxCharacters: Self.maxLinkTitleCharacters
        )
        favicon = nil
        heroImage = nil
        summaryText = ""
        detailsText = ""
        descriptionText = ""
        providerSymbolName = nil
        refreshAdaptiveTextTone(with: nil)
        sourceURLForFooter = nil

        guard DeckUserDefaults.enableLinkPreview else { return }
        isLoading = true

        loadingTask = Task {
            let wantsArtwork = AppleStreamingMetadataResolver.isCandidateURL(url)
            let metadata = await LinkMetadataService.shared.metadata(for: url, includeImage: wantsArtwork)
            if Task.isCancelled {
                await MainActor.run {
                    guard currentURLString == urlString else { return }
                    isLoading = false
                }
                return
            }
            await MainActor.run {
                guard currentURLString == urlString else { return }

                let resolvedAppleStyle = Self.isAppleStreamingProvider(
                    providerName: metadata.providerName,
                    providerSymbolName: metadata.providerSymbolName
                )
                resolvedAppleStreamingStyle = resolvedAppleStyle
                providerSymbolName = metadata.providerSymbolName

                if let title = metadata.title, !title.isEmpty {
                    pageTitle = Self.displaySafeMetadataText(
                        title,
                        maxCharacters: Self.maxLinkTitleCharacters
                    )
                }
                favicon = metadata.favicon
                heroImage = metadata.heroImage
                refreshAdaptiveTextTone(with: metadata.heroImage)
                if let summary = metadata.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                    summaryText = Self.displaySafeMetadataText(
                        summary,
                        maxCharacters: Self.maxLinkSummaryCharacters
                    )
                } else if let provider = metadata.providerName, !provider.isEmpty {
                    summaryText = Self.displaySafeMetadataText(
                        provider,
                        maxCharacters: Self.maxLinkSummaryCharacters
                    )
                }
                if let details = Self.detailsLine(publishedAt: metadata.publishedAt, duration: metadata.duration) {
                    detailsText = details
                }
                descriptionText = Self.displaySafeMetadataText(
                    metadata.contentDescription ?? "",
                    maxCharacters: Self.maxLinkDescriptionCharacters
                )
                sourceURLForFooter = metadata.sourceURL
                isLoading = false
            }
        }
    }

    private static func displaySafeMetadataText(_ text: String, maxCharacters: Int) -> String {
        let clipped = middleTruncated(
            text.trimmingCharacters(in: .whitespacesAndNewlines),
            maxCharacters: maxCharacters,
            headCharacters: max(1, Int(Double(maxCharacters) * 0.68)),
            tailCharacters: max(0, Int(Double(maxCharacters) * 0.20))
        )
        guard clipped.count > maxLinkPreviewUnbrokenRunCharacters else { return clipped }

        var output = String()
        output.reserveCapacity(clipped.count)

        var runStart = clipped.startIndex
        var cursor = clipped.startIndex
        var runLength = 0

        func appendRun(upTo runEnd: String.Index) {
            guard runStart < runEnd else { return }
            let run = String(clipped[runStart..<runEnd])
            if runLength > maxLinkPreviewUnbrokenRunCharacters {
                output.append(
                    middleTruncated(
                        run,
                        maxCharacters: maxLinkPreviewUnbrokenRunCharacters,
                        headCharacters: 62,
                        tailCharacters: 22
                    )
                )
            } else {
                output.append(run)
            }
        }

        while cursor < clipped.endIndex {
            let character = clipped[cursor]
            let next = clipped.index(after: cursor)
            if character.isWhitespace {
                appendRun(upTo: cursor)
                output.append(character)
                runStart = next
                runLength = 0
            } else {
                runLength += 1
            }
            cursor = next
        }

        appendRun(upTo: clipped.endIndex)
        return output
    }

    private static func middleTruncated(
        _ text: String,
        maxCharacters: Int,
        headCharacters: Int,
        tailCharacters: Int
    ) -> String {
        guard maxCharacters > 1, text.count > maxCharacters else { return text }
        let safeTail = min(max(0, tailCharacters), maxCharacters - 1)
        let safeHead = min(max(1, headCharacters), maxCharacters - safeTail - 1)
        let headEnd = text.index(text.startIndex, offsetBy: safeHead)
        let tailStart = text.index(text.endIndex, offsetBy: -safeTail)
        return String(text[..<headEnd]) + "…" + String(text[tailStart...])
    }
}
