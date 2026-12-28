// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

@Observable
final class QRCodeViewModel {
    var url: URL?
    var qrImage: NSImage?
    var qrErrorMessage: String?
    var pageTitle: String = ""
    var isLoadingMeta: Bool = false

    static let maxScannableURLByteLength: Int = 600

    private static let titleCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 64
        return cache
    }()
    private static let previewSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8.0
        config.timeoutIntervalForResource = 12.0
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()
    private var metadataTask: Task<Void, Never>?
    
    static func shouldOfferQRCode(for url: URL) -> Bool {
        url.absoluteString.utf8.count <= maxScannableURLByteLength
    }

    func update(url: URL) {
        self.url = url
        qrErrorMessage = nil
        qrImage = Self.generateQRCode(from: url.absoluteString)
        if qrImage == nil {
            qrErrorMessage = String(localized: "链接过长，无法生成二维码")
        }
        loadMetadata(for: url)
    }

    /// `hasIcon` puts the artwork of Deck's icon in the middle, in a code that can be read without it.
    static func generateQRCode(from string: String, hasIcon: Bool = false) -> NSImage? {
        let data = Data(string.utf8)
        let correctionLevels = hasIcon ? ["Q"] : ["M", "L"]
        // Software renderer avoids allocating an in-process Metal/AGX TBDR tiler buffer (+60–100 MB).
        let softwareContext = CIContext(options: [
            .useSoftwareRenderer: true,
            .cacheIntermediates: false
        ])
        for level in correctionLevels {
            guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
            filter.setValue(data, forKey: "inputMessage")
            filter.setValue(level, forKey: "inputCorrectionLevel")

            guard let output = filter.outputImage else { continue }
            let moduleSize = 10
            let scaled = output.transformed(by: CGAffineTransform(scaleX: CGFloat(moduleSize), y: CGFloat(moduleSize)))
            guard let plain = softwareContext.createCGImage(scaled, from: scaled.extent),
                  let cgImage = hasIcon ? addingIcon(to: plain, moduleSize: moduleSize) : plain else { continue }

            return NSImage(
                cgImage: cgImage,
                size: NSSize(width: scaled.extent.width, height: scaled.extent.height)
            )
        }

        return nil
    }

    private func loadMetadata(for url: URL) {
        metadataTask?.cancel()
        pageTitle = ""
        guard DeckUserDefaults.enableLinkPreview, LinkMetadataService.canFetchPreview(for: url) else {
            isLoadingMeta = false
            return
        }
        isLoadingMeta = true

        if let host = url.host,
           let cached = Self.titleCache.object(forKey: host as NSString) {
            pageTitle = cached as String
            isLoadingMeta = false
            return
        }

        metadataTask = Task {
            let title = await fetchTitle(from: url)
            await MainActor.run {
                guard !Task.isCancelled else { return }
                self.pageTitle = title ?? ""
                self.isLoadingMeta = false
            }
        }
    }

    private func fetchTitle(from url: URL) async -> String? {
        do {
            var request = URLRequest(url: url)
            request.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko)",
                forHTTPHeaderField: "User-Agent"
            )
            let (data, _) = try await Self.previewSession.data(for: request)
            guard let html = String(data: data, encoding: .utf8),
                  let title = extractTitle(from: html),
                  !title.isEmpty else {
                return nil
            }

            if let host = url.host {
                Self.titleCache.setObject(title as NSString, forKey: host as NSString)
            }
            return title
        } catch {
            return nil
        }
    }

    private func extractTitle(from html: String) -> String? {
        if let range = html.range(of: "<title[^>]*>([^<]+)</title>", options: [.regularExpression, .caseInsensitive]) {
            let titleHTML = String(html[range])
            let title = titleHTML
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
            return title.isEmpty ? nil : String(title.prefix(120))
        }
        return nil
    }
}
