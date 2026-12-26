// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The dots of the wave below the cards.
nonisolated enum AmbientWaveField {
    /// The dots fade out toward both ends, before the corners of the panel begin.
    private static let fade: Double = 72
    /// How strong a dot is by its distance from the crest, in 1/32 of a row.
    private static let crest: [Double] = (0..<160).map { exp(-pow(Double($0) / 32 / 0.62, 2)) }
    /// The same below the crest, where the water grows darker with the depth.
    private static let water: [Double] = (0..<160).map { 0.42 * exp(-Double($0) / 32 / 1.5) }

    /// Fills `pixels`, which are clear and `columns * pitch` wide, premultiplied and with alpha in the top byte.
    /// `second` is the strength of a second strand that mirrors the first, `light` the place of a passing light.
    static func fill(
        _ pixels: UnsafeMutablePointer<UInt32>, columns: Int, rows: Int, pitch: Int, dot: Int, scale: Double, isDark: Bool, phase: Double,
        amplitude: Double, second: Double, light: Double?
    ) {
        let width = columns * pitch
        let end = Double(width) / scale
        let strongest = isDark ? 0.70 : 0.56
        let faintest = isDark ? 0.045 : 0.035
        let middle = Double(rows - 1) / 2
        let ink: UInt32 = isDark ? 0x0101_0101 : 0x0100_0000
        crest.withUnsafeBufferPointer { crest in
            water.withUnsafeBufferPointer { water in
                for column in 0..<columns {
                    let x = Double(column * pitch) / scale
                    let edge = min(1, min(x, end - x) / fade)
                    let presence = edge * edge * (3 - 2 * edge)
                    guard presence > 0 else { continue }
                    let swell = 0.74 + 0.26 * sin(x * 0.0058 - phase * 0.38)
                    let wave = 0.62 * sin(x * 0.047 - phase * 1.25) + 0.38 * sin(x * 0.0193 + phase * 0.62)
                    let top = middle - 0.35 + wave * swell * amplitude * middle
                    let mirrored = 2 * middle - 0.7 - top
                    let glow = light.map { abs(x - $0) < 180 ? 0.7 * exp(-pow((x - $0) / 58, 2)) : 0 } ?? 0
                    for row in 0..<rows {
                        let depth = Double(row) - top
                        let step = min(159, Int(abs(depth) * 32))
                        var strength = crest[step]
                        if depth > 0 { strength = max(strength, water[step] * (1 - second)) }
                        if second > 0.01 { strength = max(strength, second * crest[min(159, Int(abs(Double(row) - mirrored) * 32))]) }
                        strength = min(1.3, strength * (0.8 + 0.2 * swell) + glow)
                        let alpha = min(255, 255 * (faintest + (strongest - faintest) * strength) * presence)
                        stamp(UInt32(alpha) * ink, corner: UInt32(alpha / 2) * ink, at: pixels + row * pitch * width + column * pitch, size: dot, width: width)
                    }
                }
            }
        }
    }

    /// One dot, round as far as its few pixels allow.
    private static func stamp(_ full: UInt32, corner: UInt32, at start: UnsafeMutablePointer<UInt32>, size: Int, width: Int) {
        for row in 0..<size {
            let line = start + row * width
            for column in 0..<size { line[column] = full }
        }
        guard size > 2 else { return }
        let last = start + (size - 1) * width
        (start[0], start[size - 1], last[0], last[size - 1]) = (corner, corner, corner, corner)
    }
}
