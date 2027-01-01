// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum PreviewWindowHeight {
    case standard  // Regular content
    case media     // Content needing more room, such as images
    case extended  // Content needing the most room, such as PDFs
    case appleStream // Apple Music / Podcasts preview

    var windowSize: CGSize {
        CGSize(width: windowWidth, height: contentHeight + PreviewChromeMetrics.infoBarHeight + PreviewChromeMetrics.outerPadding)
    }

    private var contentHeight: CGFloat {
        switch self {
        case .standard: return 250
        case .media: return 420
        case .extended: return 400
        case .appleStream: return 250
        }
    }

    private var windowWidth: CGFloat {
        switch self {
        case .standard, .appleStream:
            return 520
        case .media:
            return 680
        case .extended:
            return 560
        }
    }

    static func forItem(_ item: ClipboardItem) -> PreviewWindowHeight {
        if item.itemType == .url,
           let url = item.url,
           AppleStreamingMetadataResolver.isCandidateURL(url),
           url.host?.lowercased() != "apple.co" {
            return .appleStream
        }
        if item.itemType == .color {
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
