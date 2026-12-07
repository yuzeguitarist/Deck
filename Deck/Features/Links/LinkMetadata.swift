// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation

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
