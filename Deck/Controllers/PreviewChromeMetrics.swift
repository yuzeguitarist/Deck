// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum PreviewChromeMetrics {
    static let outerPadding: CGFloat = 40
    static let infoBarHeight: CGFloat = 36
    static let actionHeight: CGFloat = 22
    static let actionHorizontalPadding: CGFloat = 8
    static let actionHoverFill = Const.adaptiveGray(0.08, darkOpacity: 0.15)
}
