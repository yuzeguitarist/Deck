// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import Network
import os.lock

final class LinkMetadataService: @unchecked Sendable {
    nonisolated private static let initState = OSAllocatedUnfairLock(initialState: false)
    nonisolated static var isInitialized: Bool { initState.withLock { $0 } }

    static let shared: LinkMetadataService = {
        initState.withLock { $0 = true }
        return LinkMetadataService()
    }()

    static func clearArtworkCachesIfInitialized() {
        guard isInitialized else { return }
        shared.clearArtworkCaches()
    }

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
    /// How often something was forgotten. What began to load before that is not kept.
    private var forgotten = 0

    private let faviconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 512 * 1024
        return cache
    }()

    private let heroImageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 16
        cache.totalCostLimit = 2 * 1024 * 1024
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
            forgetCacheKey(cacheOrder.removeFirst())
        }
    }

    /// Nothing of the page stays in the memory. Who still waits for it gets it all the same.
    func forget(_ url: URL) {
        let key = normalizedURL(url).absoluteString
        withCache {
            forgotten += 1
            cacheOrder.removeAll { $0 == key }
            forgetCacheKey(key)
            heroImageCache.removeObject(forKey: key as NSString)
        }
    }

    private func forgetCacheKey(_ key: String) {
        titleCache.removeValue(forKey: key)
        summaryCache.removeValue(forKey: key)
        imageURLCache.removeValue(forKey: key)
        providerNameCache.removeValue(forKey: key)
        providerSymbolCache.removeValue(forKey: key)
        publishedAtCache.removeValue(forKey: key)
        durationCache.removeValue(forKey: key)
        contentDescriptionCache.removeValue(forKey: key)
        sourceURLCache.removeValue(forKey: key)
    }

    func prefetch(for url: URL, includeImage: Bool = true) {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            _ = await self.metadata(for: url, includeImage: includeImage)
        }
    }

    /// Icons stay: they are small, and without them every link card began with a globe when the panel opened.
    func clearArtworkCaches() {
        heroImageCache.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    /// What is known without asking the network, if it is all there.
    func readyMetadata(for url: URL, includeImage: Bool) -> LinkMetadata? {
        let targetURL = normalizedURL(url)
        guard Self.canFetchPreview(for: targetURL) else { return nil }
        return cachedMetadata(
            forKey: targetURL.absoluteString, host: targetURL.host ?? targetURL.absoluteString, url: targetURL, includeImage: includeImage
        )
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
        let forgottenBefore = withCache { forgotten }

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
            guard forgotten == forgottenBefore else { return }
            if let title, !title.isEmpty { titleCache[key] = title }
            if let summary, !summary.isEmpty { summaryCache[key] = summary }
            if let imageURL { imageURLCache[key] = imageURL }
            if let providerName, !providerName.isEmpty { providerNameCache[key] = providerName }
            if let providerSymbolName, !providerSymbolName.isEmpty { providerSymbolCache[key] = providerSymbolName }
            if let publishedAt { publishedAtCache[key] = publishedAt.timeIntervalSince1970 }
            if let duration { durationCache[key] = duration }
            if let contentDescription, !contentDescription.isEmpty { contentDescriptionCache[key] = contentDescription }
            if let sourceURL { sourceURLCache[key] = sourceURL }
            if let heroImage { heroImageCache.setObject(heroImage, forKey: key as NSString, cost: Self.decodedByteCost(of: heroImage)) }
            touchCacheKey(key)
        }

        if let favicon { faviconCache.setObject(favicon, forKey: host as NSString) }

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

    /// Largest edge, in pixels, kept for remote preview images (sized for 2x cards & preview).
    private static let maxDecodedImagePixelSize = 512

    nonisolated static func downsampledImage(from data: Data, maxPixelSize: Int) -> NSImage? {
        autoreleasepool {
            let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
                  CGImageSourceGetCount(source) > 0 else {
                return nil
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
            let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
            let targetPixelSize = max(1, min(maxPixelSize, Int(max(pixelWidth, pixelHeight).rounded(.up))))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceShouldCache: false,
                kCGImageSourceThumbnailMaxPixelSize: targetPixelSize
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let scale = (pixelWidth > 0 && pixelHeight > 0)
                ? max(pixelWidth, pixelHeight) / Double(max(1, max(thumbnail.width, thumbnail.height)))
                : 1.0
            return NSImage(
                cgImage: thumbnail,
                size: NSSize(width: Double(thumbnail.width) * scale, height: Double(thumbnail.height) * scale)
            )
        }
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
