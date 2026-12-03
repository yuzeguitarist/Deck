// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

@Observable
final class PreviewContentViewModel {
    var item: ClipboardItem?
    var heightMode: PreviewWindowHeight = .standard
}
