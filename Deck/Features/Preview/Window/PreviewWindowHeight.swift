// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum PreviewWindowHeight {
    case standard  // Regular content
    case media     // Content needing more room, such as images
    case extended  // Content needing the most room, such as PDFs
    case appleStream // Apple Music / Podcasts preview

    var contentHeight: CGFloat {
        switch self {
        case .standard: return 250
        case .media: return 420
        case .extended: return 400
        case .appleStream: return 250
        }
    }

    var windowHeight: CGFloat {
        contentHeight + PreviewChromeMetrics.infoBarHeight + PreviewChromeMetrics.outerPadding
    }

    var windowWidth: CGFloat {
        switch self {
        case .standard, .appleStream:
            return 520
        case .media:
            return 680
        case .extended:
            return 560
        }
    }

    var contentWidth: CGFloat {
        windowWidth - 40
    }

    static func forItem(_ item: ClipboardItem) -> PreviewWindowHeight {
        if item.itemType == .url,
           let url = item.url,
           AppleStreamingMetadataResolver.isCandidateURL(url),
           url.host?.lowercased() != "apple.co" {
            return .appleStream
        }
        if item.isPDF || item.isMarkdownFile || item.officePreviewPath != nil {
            return .extended
        }
        if item.itemType == .image {
            return .media
        }
        if item.itemType == .file,
           let paths = item.filePaths,
           paths.contains(where: FilePreviewRules.requiresExtendedHeight) {
            return .extended
        }
        if item.itemType == .file,
           let paths = item.filePaths,
           paths.contains(where: FilePreviewRules.requiresMediaHeight) {
            return .media
        }
        return .standard
    }
}
