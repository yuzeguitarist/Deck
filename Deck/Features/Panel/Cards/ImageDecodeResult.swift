// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

struct ImageDecodeResult: @unchecked Sendable {
    let image: CGImage
    let pixelSize: CGSize?
}
