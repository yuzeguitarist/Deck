// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

final class QRCodeOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
