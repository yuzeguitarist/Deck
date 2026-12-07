// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

enum OrbitResources {
    static func iconImage() -> NSImage? {
        let candidates = [
            Bundle.main.url(forResource: "OrbitIcon", withExtension: "png", subdirectory: "Orbit"),
            Bundle.main.url(forResource: "OrbitIcon", withExtension: "png")
        ]

        for url in candidates.compactMap({ $0 }) {
            if let image = NSImage(contentsOf: url) {
                image.isTemplate = false
                return image
            }
        }

        return nil
    }

    nonisolated static func orbitZipURL() -> URL? {
        Bundle.main.url(forResource: "OrbitApp", withExtension: "zip", subdirectory: "Orbit")
            ?? Bundle.main.url(forResource: "OrbitApp", withExtension: "zip")
    }
}
