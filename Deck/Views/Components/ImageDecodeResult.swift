// Copyright © 2024–2026 Yuze Pan. All rights reserved.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

struct ImageDecodeResult: @unchecked Sendable {
    let image: CGImage
    let pixelSize: CGSize?
}
