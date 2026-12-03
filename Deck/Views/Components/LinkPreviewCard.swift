// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import Network
import ImageIO

struct LinkMetadata: @unchecked Sendable {
    let url: URL
    let host: String
    let title: String?
    let summary: String?
    let favicon: NSImage?
    let heroImage: NSImage?
    let providerName: String?
    let providerSymbolName: String?
    let publishedAt: Date?
    let duration: TimeInterval?
    let contentDescription: String?
    let sourceURL: URL?

    init(url: URL, host: String, title: String?, summary: String?, favicon: NSImage?, heroImage: NSImage?,
         providerName: String? = nil, providerSymbolName: String? = nil, publishedAt: Date? = nil,
         duration: TimeInterval? = nil, contentDescription: String? = nil, sourceURL: URL? = nil) {
        self.url = url
        self.host = host
        self.title = title
        self.summary = summary
        self.favicon = favicon
        self.heroImage = heroImage
        self.providerName = providerName
        self.providerSymbolName = providerSymbolName
        self.publishedAt = publishedAt
        self.duration = duration
        self.contentDescription = contentDescription
        self.sourceURL = sourceURL
    }
}

final class LinkMetadataService: @unchecked Sendable {
    static let shared = LinkMetadataService()

    private let cacheQueue = DispatchQueue(label: "deck.linkmetadata.cache", qos: .userInitiated)
    private let cacheQueueKey = DispatchSpecificKey<Void>()
    private let cacheLimit = 500
    private var cacheOrder: [String] = []
    private var titleCache: [String: String] = [:]
    private var summaryCache: [String: String] = [:]
    private var imageURLCache: [String: URL] = [:]
    private var providerNameCache: [String: String] = [:]
    private var providerSymbolCache: [String: String] = [:]
    private var publishedAtCache: [String: TimeInterval] = [:]
    private var durationCache: [String: TimeInterval] = [:]
    private var contentDescriptionCache: [String: String] = [:]
    private var sourceURLCache: [String: URL] = [:]
    private var inFlight: [String: Task<LinkMetadata, Never>] = [:]

    private let faviconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    private let heroImageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 120
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    private let session: URLSession
    private let maxHTMLBytes = 512 * 1024

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8.0
        config.timeoutIntervalForResource = 15.0
        config.waitsForConnectivity = true
        config.urlCache = URLCache(memoryCapacity: 2 * 1024 * 1024, diskCapacity: 0, diskPath: nil)
        session = URLSession(configuration: config)
        cacheQueue.setSpecific(key: cacheQueueKey, value: ())
    }

    @discardableResult
    private func withCache<T>(_ work: () -> T) -> T {
        if DispatchQueue.getSpecific(key: cacheQueueKey) != nil {
            return work()
        }
        return cacheQueue.sync(execute: work)
    }

    private func touchCacheKey(_ key: String) {
        if let index = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: index)
        }
        cacheOrder.append(key)
        trimCacheIfNeeded()
    }

    private func trimCacheIfNeeded() {
        while cacheOrder.count > cacheLimit {
            let victim = cacheOrder.removeFirst()
            titleCache.removeValue(forKey: victim)
            summaryCache.removeValue(forKey: victim)
            imageURLCache.removeValue(forKey: victim)
            providerNameCache.removeValue(forKey: victim)
            providerSymbolCache.removeValue(forKey: victim)
            publishedAtCache.removeValue(forKey: victim)
            durationCache.removeValue(forKey: victim)
            contentDescriptionCache.removeValue(forKey: victim)
            sourceURLCache.removeValue(forKey: victim)
        }
    }

    func prefetch(for url: URL, includeImage: Bool = true) {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            _ = await self.metadata(for: url, includeImage: includeImage)
        }
    }

    func clearArtworkCaches() {
        faviconCache.removeAllObjects()
        heroImageCache.removeAllObjects()
    }

    func metadata(for url: URL, includeImage: Bool) async -> LinkMetadata {
        let targetURL = normalizedURL(url)
        let host = targetURL.host ?? targetURL.absoluteString
        guard Self.canFetchPreview(for: targetURL) else {
            return LinkMetadata(url: targetURL, host: host, title: nil, summary: nil, favicon: nil, heroImage: nil)
        }
        let key = targetURL.absoluteString

        if let cached = cachedMetadata(forKey: key, host: host, url: targetURL, includeImage: includeImage) {
            return cached
        }

        if let inflight = inFlightTask(forKey: key) {
            let result = await inflight.value
            if includeImage && result.heroImage == nil {
                return await loadMetadata(for: targetURL, includeImage: true)
            }
            return result
        }

        let task = Task {
            await loadMetadata(for: targetURL, includeImage: includeImage)
        }
        setInFlight(task: task, forKey: key)
        let result = await task.value
        clearInFlight(forKey: key)
        return result
    }

    private func cachedMetadata(forKey key: String, host: String, url: URL, includeImage: Bool) -> LinkMetadata? {
        let favicon = faviconCache.object(forKey: host as NSString)
        let heroImage = heroImageCache.object(forKey: key as NSString)

        let (title, summary, providerName, providerSymbolName, publishedAt, duration, contentDescription, sourceURL) = withCache {
            (
                titleCache[key],
                summaryCache[key],
                providerNameCache[key],
                providerSymbolCache[key],
                publishedAtCache[key],
                durationCache[key],
                contentDescriptionCache[key],
                sourceURLCache[key]
            )
        }

        let needsTitle = title == nil
        let needsFavicon = favicon == nil
        let needsSummary = includeImage && summary == nil
        let needsHero = includeImage && heroImage == nil

        guard !(needsTitle || needsFavicon || needsSummary || needsHero) else { return nil }

        withCache {
            touchCacheKey(key)
        }

        return LinkMetadata(
            url: url,
            host: host,
            title: title,
            summary: summary,
            favicon: favicon,
            heroImage: heroImage,
            providerName: providerName,
            providerSymbolName: providerSymbolName,
            publishedAt: publishedAt.map { Date(timeIntervalSince1970: $0) },
            duration: duration,
            contentDescription: contentDescription,
            sourceURL: sourceURL
        )
    }

    private func inFlightTask(forKey key: String) -> Task<LinkMetadata, Never>? {
        withCache { inFlight[key] }
    }

    private func setInFlight(task: Task<LinkMetadata, Never>, forKey key: String) {
        withCache { inFlight[key] = task }
    }

    private func clearInFlight(forKey key: String) {
        withCache { inFlight.removeValue(forKey: key) }
    }

    private func loadMetadata(for url: URL, includeImage: Bool) async -> LinkMetadata {
        let key = url.absoluteString
        let host = url.host ?? url.absoluteString

        var title: String?
        var summary: String?
        var imageURL: URL?
        var providerName: String?
        var providerSymbolName: String?
        var publishedAt: Date?
        var duration: TimeInterval?
        var contentDescription: String?
        var sourceURL: URL?
        var favicon = faviconCache.object(forKey: host as NSString)
        var heroImage = heroImageCache.object(forKey: key as NSString)

        let cached = withCache {
            (
                titleCache[key],
                summaryCache[key],
                imageURLCache[key],
                providerNameCache[key],
                providerSymbolCache[key],
                publishedAtCache[key],
                durationCache[key],
                contentDescriptionCache[key],
                sourceURLCache[key]
            )
        }
        title = cached.0
        summary = cached.1
        imageURL = cached.2
        providerName = cached.3
        providerSymbolName = cached.4
        publishedAt = cached.5.map { Date(timeIntervalSince1970: $0) }
        duration = cached.6
        contentDescription = cached.7
        sourceURL = cached.8

        if AppleStreamingMetadataResolver.isCandidateURL(url),
           let enriched = await AppleStreamingMetadataResolver.shared.enrich(url: url, includeDetails: includeImage) {
            providerName = enriched.providerName
            providerSymbolName = enriched.providerSymbolName
            if title == nil { title = enriched.title }
            if summary == nil { summary = enriched.summary }
            if imageURL == nil { imageURL = enriched.artworkURL }
            publishedAt = enriched.publishedAt
            duration = enriched.duration
            contentDescription = enriched.descriptionText
            sourceURL = enriched.sourceURL
        }

        var html: String?
        let needsHTML = title == nil || (includeImage && (summary == nil || imageURL == nil))
        if needsHTML {
            html = await fetchHTML(from: url)
            if let html {
                // Release the parsed tags before scanning for fallback content.
                do {
                    let metaTags = parseTags(named: "meta", in: html)
                    if title == nil {
                        title = extractMetaContent(from: metaTags, names: ["og:title", "twitter:title"])
                    }
                    if summary == nil {
                        summary = extractMetaContent(
                            from: metaTags,
                            names: ["og:description", "twitter:description", "description"]
                        )
                    }
                    if imageURL == nil {
                        imageURL = extractMetaURL(
                            from: metaTags,
                            names: ["og:image", "og:image:secure_url", "twitter:image", "twitter:image:src"],
                            baseURL: url
                        )
                    }
                }
                if title == nil {
                    title = extractTagContent(html, pattern: "<title[^>]*>(.*?)</title>")
                }
                if imageURL == nil {
                    imageURL = extractFirstImageURL(from: html, baseURL: url)
                }
            }
        }

        if favicon == nil {
            favicon = await loadFavicon(from: url, html: html)
        }

        if includeImage, heroImage == nil, let imageURL {
            heroImage = await fetchImage(imageURL)
        }

        withCache {
            if let title, !title.isEmpty { titleCache[key] = title }
            if let summary, !summary.isEmpty { summaryCache[key] = summary }
            if let imageURL { imageURLCache[key] = imageURL }
            if let providerName, !providerName.isEmpty { providerNameCache[key] = providerName }
            if let providerSymbolName, !providerSymbolName.isEmpty { providerSymbolCache[key] = providerSymbolName }
            if let publishedAt { publishedAtCache[key] = publishedAt.timeIntervalSince1970 }
            if let duration { durationCache[key] = duration }
            if let contentDescription, !contentDescription.isEmpty { contentDescriptionCache[key] = contentDescription }
            if let sourceURL { sourceURLCache[key] = sourceURL }
            touchCacheKey(key)
        }

        if let favicon { faviconCache.setObject(favicon, forKey: host as NSString) }
        if let heroImage { heroImageCache.setObject(heroImage, forKey: key as NSString, cost: Self.decodedByteCost(of: heroImage)) }

        return LinkMetadata(
            url: url,
            host: host,
            title: title,
            summary: summary,
            favicon: favicon,
            heroImage: heroImage,
            providerName: providerName,
            providerSymbolName: providerSymbolName,
            publishedAt: publishedAt,
            duration: duration,
            contentDescription: contentDescription,
            sourceURL: sourceURL
        )
    }

    private func normalizedURL(_ url: URL) -> URL {
        if url.scheme == nil || url.scheme?.isEmpty == true,
           let newURL = URL(string: "https://\(url.absoluteString)") {
            return newURL
        }
        return url
    }

    static func canFetchPreview(for url: URL) -> Bool {
        guard url.scheme?.lowercased() == "http", let host = url.host(percentEncoded: false) else {
            return true
        }

        // ATS rejects cleartext requests to public IP literals. Local addresses can still serve previews.
        if let address = IPv4Address(host) {
            return isLocalPreviewAddress(address)
        }
        if let address = IPv6Address(host) {
            if address.isIPv4Mapped, let ipv4 = address.asIPv4 {
                return isLocalPreviewAddress(ipv4)
            }
            return address.isLoopback || address.isLinkLocal || address.isUniqueLocal
        }
        return true
    }

    private static func isLocalPreviewAddress(_ address: IPv4Address) -> Bool {
        let bytes = address.rawValue
        return address.isLinkLocal || bytes[0] == 127 || bytes[0] == 10
            || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 192 && bytes[1] == 168)
    }

    private func fetchHTML(from url: URL) async -> String? {
        do {
            var request = URLRequest(url: url)
            request.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                forHTTPHeaderField: "User-Agent"
            )
            request.cachePolicy = .returnCacheDataElseLoad
            let (data, _) = try await session.data(for: request)

            let truncated = data.count > maxHTMLBytes ? data.prefix(maxHTMLBytes) : data
            if let html = String(data: Data(truncated), encoding: .utf8) {
                return html
            }
            return String(data: Data(truncated), encoding: .isoLatin1)
        } catch {
            await log.debug("Failed to load HTML: \(error.localizedDescription)")
            return nil
        }
    }

    private func extractTagContent(_ html: String, pattern: String) -> String? {
        guard let regex = RegexCache.shared.regex(
            for: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return nil
        }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        let raw = ns.substring(with: match.range(at: 1))
        return normalizeText(raw, maxLength: 140)
    }

    private func extractMetaContent(from metaTags: [[String: String]], names: [String]) -> String? {
        let wanted = Set(names.map { $0.lowercased() })
        for attrs in metaTags {
            let name = (attrs["property"] ?? attrs["name"])?.lowercased()
            guard let name, wanted.contains(name) else { continue }
            if let content = attrs["content"],
               let normalized = normalizeText(content, maxLength: 180) {
                return normalized
            }
        }
        return nil
    }

    private func extractMetaURL(from metaTags: [[String: String]], names: [String], baseURL: URL) -> URL? {
        let wanted = Set(names.map { $0.lowercased() })
        for attrs in metaTags {
            let name = (attrs["property"] ?? attrs["name"])?.lowercased()
            guard let name, wanted.contains(name) else { continue }
            if let content = attrs["content"],
               let url = resolveURL(content, baseURL: baseURL) {
                return url
            }
        }
        return nil
    }

    private func extractFirstImageURL(from html: String, baseURL: URL) -> URL? {
        for attrs in parseTags(named: "img", in: html) {
            if let src = attrs["src"] ?? attrs["data-src"] ?? attrs["data-original"],
               let url = resolveURL(src, baseURL: baseURL) {
                return url
            }
            if let srcset = attrs["srcset"]?.split(separator: ",").first,
               let first = srcset.split(separator: " ").first,
               let url = resolveURL(String(first), baseURL: baseURL) {
                return url
            }
        }
        return nil
    }

    private func loadFavicon(from url: URL, html: String?) async -> NSImage? {
        guard let host = url.host else { return nil }

        if let googleFaviconURL = URL(string: "https://www.google.com/s2/favicons?domain=\(host)&sz=64"),
           let img = await fetchImage(googleFaviconURL) {
            return img
        }

        if let ddgURL = URL(string: "https://icons.duckduckgo.com/ip3/\(host).ico"),
           let img = await fetchImage(ddgURL) {
            return img
        }

        let scheme = url.scheme ?? "https"
        if let base = URL(string: "\(scheme)://\(host)") {
            let fallbacks = [
                base.appendingPathComponent("favicon.ico"),
                base.appendingPathComponent("apple-touch-icon.png"),
                base.appendingPathComponent("favicon.png")
            ]
            for candidate in fallbacks {
                if let img = await fetchImage(candidate) {
                    return img
                }
            }
        }

        if let html, let iconURL = extractIconURL(from: html, baseURL: url) {
            return await fetchImage(iconURL)
        }

        return nil
    }

    private func extractIconURL(from html: String, baseURL: URL) -> URL? {
        for attrs in parseTags(named: "link", in: html) {
            guard let rel = attrs["rel"]?.lowercased(),
                  rel.contains("icon"),
                  let href = attrs["href"] else { continue }
            if let url = resolveURL(href, baseURL: baseURL) {
                return url
            }
        }
        return nil
    }

    private func parseTags(named name: String, in html: String) -> [[String: String]] {
        let pattern = "<\(name)\\s+[^>]*>"
        guard let regex = RegexCache.shared.regex(for: pattern, options: [.caseInsensitive]) else {
            return []
        }

        let ns = html as NSString
        var results: [[String: String]] = []
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: match.range)
            let attrs = parseAttributes(tag)
            if !attrs.isEmpty {
                results.append(attrs)
            }
        }
        return results
    }

    private func parseAttributes(_ tag: String) -> [String: String] {
        let pattern = "([a-zA-Z0-9:_-]+)\\s*=\\s*([\"'])(.*?)\\2"
        guard let regex = RegexCache.shared.regex(for: pattern) else {
            return [:]
        }

        let ns = tag as NSString
        var attrs: [String: String] = [:]
        for match in regex.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges >= 4 else { continue }
            let key = ns.substring(with: match.range(at: 1)).lowercased()
            let value = ns.substring(with: match.range(at: 3))
            attrs[key] = value
        }
        return attrs
    }

    private func resolveURL(_ raw: String, baseURL: URL) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("//"), let scheme = baseURL.scheme {
            return URL(string: "\(scheme):\(trimmed)")
        }
        return URL(string: trimmed, relativeTo: baseURL)?.absoluteURL
    }

    private func normalizeText(_ text: String, maxLength: Int) -> String? {
        let decoded = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
        let collapsed = decoded.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        let trimmed = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count > maxLength {
            return String(trimmed.prefix(maxLength))
        }
        return trimmed
    }

    /// Largest edge, in pixels, kept for remote preview images (enough for the
    /// preview window on a 2x display). Full-size decoding can cost 10+ MB per image.
    private static let maxDecodedImagePixelSize = 1_600

    nonisolated static func downsampledImage(from data: Data, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            let image = NSImage(data: data)
            return image?.isValid == true ? image : nil
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        guard pixelWidth > Double(maxPixelSize) || pixelHeight > Double(maxPixelSize) else {
            let image = NSImage(data: data)
            return image?.isValid == true ? image : nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // Keep the same aspect ratio the full image would have reported.
        let scale = max(pixelWidth, pixelHeight) / Double(max(thumbnail.width, thumbnail.height))
        return NSImage(cgImage: thumbnail, size: NSSize(width: Double(thumbnail.width) * scale, height: Double(thumbnail.height) * scale))
    }

    nonisolated static func decodedByteCost(of image: NSImage) -> Int {
        let pixels = image.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0
        return max(1, pixels * 4)
    }

    private func fetchImage(_ url: URL) async -> NSImage? {
        if url.scheme == "data" {
            if let dataRange = url.absoluteString.range(of: ",") {
                let b64 = String(url.absoluteString[dataRange.upperBound...])
                if let data = Data(base64Encoded: b64),
                   let img = NSImage(data: data) {
                    return img
                }
            }
            return nil
        }

        guard Self.canFetchPreview(for: url), url.pathExtension.lowercased() != "svg" else { return nil }

        var request = URLRequest(url: url)
        request.setValue(
            "image/avif,image/webp,image/apng,image/*;q=0.8,*/*;q=0.5",
            forHTTPHeaderField: "Accept"
        )
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko)",
            forHTTPHeaderField: "User-Agent"
        )
        request.cachePolicy = .returnCacheDataElseLoad

        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                return nil
            }
            if let image = Self.downsampledImage(from: data, maxPixelSize: Self.maxDecodedImagePixelSize) {
                return image
            }
        } catch {
            await log.debug("Failed to fetch image: \(error.localizedDescription)")
        }

        return nil
    }
}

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

    var body: some View {
        if let url = item.url {
            ZStack(alignment: .bottomLeading) {
                previewVisualArea(url: url)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                CodeFooterBlurOverlay()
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
                    Image(nsImage: heroImage)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .blur(radius: 14)
                        .opacity(0.65)
                        .clipped()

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
