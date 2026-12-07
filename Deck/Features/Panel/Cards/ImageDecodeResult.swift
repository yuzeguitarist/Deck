// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

struct ImageDecodeResult: @unchecked Sendable {
    let image: CGImage
    let pixelSize: CGSize?
}
