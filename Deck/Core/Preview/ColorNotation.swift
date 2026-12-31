// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A color of the sRGB space, written the ways design tools and code expect it.
nonisolated struct ColorNotation: Hashable, Sendable {
    /// From 0 to 1.
    let red, green, blue: Double
    var alpha = 1.0

    var hex: String {
        let parts = [red, green, blue] + (alpha < 1 ? [alpha] : [])
        return "#" + parts.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }

    var rgb: String {
        let parts = [red, green, blue].map { "\(Int(($0 * 255).rounded()))" }
        return function("rgb", parts, separator: ", ")
    }

    var hsl: String {
        let (hue, chroma, highest) = hueAndChroma
        let lightness = highest - chroma / 2
        let saturation = chroma == 0 ? 0 : chroma / (1 - abs(2 * lightness - 1))
        return function("hsl", ["\(Int(hue.rounded()))", Self.percent(saturation), Self.percent(lightness)], separator: ", ")
    }

    var hsb: String {
        let (hue, chroma, highest) = hueAndChroma
        return "\(Int(hue.rounded()))°, \(Self.percent(highest == 0 ? 0 : chroma / highest)), \(Self.percent(highest))"
    }

    var oklch: String {
        let lab = oklab
        let chroma = hypot(lab.a, lab.b)
        // The hue of a gray is only noise.
        let hue = chroma < 0.0005 ? 0 : (atan2(lab.b, lab.a) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        return function("oklch", [String(format: "%.1f%%", lab.lightness * 100), String(format: "%.3f", chroma), String(format: "%.1f", hue)], separator: " ")
    }

    var swiftUI: String {
        let parts = [("red", red), ("green", green), ("blue", blue)] + (alpha < 1 ? [("opacity", alpha)] : [])
        return "Color(" + parts.map { "\($0.0): " + String(format: "%.3f", $0.1) }.joined(separator: ", ") + ")"
    }

    private func function(_ name: String, _ parts: [String], separator: String) -> String {
        guard alpha < 1 else { return "\(name)(\(parts.joined(separator: separator)))" }
        let opacity = Self.percent(alpha)
        return separator == " " ? "\(name)(\(parts.joined(separator: " ")) / \(opacity))" : "\(name)a(\((parts + [opacity]).joined(separator: separator)))"
    }

    private static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }

    private var hueAndChroma: (hue: Double, chroma: Double, highest: Double) {
        let highest = max(red, green, blue), chroma = highest - min(red, green, blue)
        guard chroma > 0 else { return (0, 0, highest) }
        let sector = switch highest {
        case red: ((green - blue) / chroma).truncatingRemainder(dividingBy: 6)
        case green: (blue - red) / chroma + 2
        default: (red - green) / chroma + 4
        }
        return ((sector * 60 + 360).truncatingRemainder(dividingBy: 360), chroma, highest)
    }

    // MARK: - Contrast

    /// The relative luminance of WCAG 2.
    var luminance: Double {
        0.2126 * Self.linear(red) + 0.7152 * Self.linear(green) + 0.0722 * Self.linear(blue)
    }

    /// The contrast ratio of WCAG 2, from 1 to 21.
    func contrast(with other: ColorNotation) -> Double {
        let (one, two) = (luminance, other.luminance)
        return (max(one, two) + 0.05) / (min(one, two) + 0.05)
    }

    static let white = ColorNotation(red: 1, green: 1, blue: 1)
    static let black = ColorNotation(red: 0, green: 0, blue: 0)

    // MARK: - Tones

    /// The same hue from light to dark, in steps that look even.
    func tones(count: Int) -> [ColorNotation] {
        let lab = oklab
        return (0..<count).map { step in
            let lightness = 0.96 - 0.78 * Double(step) / Double(max(1, count - 1))
            // Very light and very dark tones have room for less chroma, so it shrinks until the color exists.
            var (low, high) = (0.0, 1.0)
            for _ in 0..<12 {
                let share = (low + high) / 2
                if Self.components(lightness: lightness, a: lab.a * share, b: lab.b * share).allSatisfy({ (-0.0005...1.0005).contains($0) }) {
                    low = share
                } else {
                    high = share
                }
            }
            let parts = Self.components(lightness: lightness, a: lab.a * low, b: lab.b * low).map { min(1, max(0, $0)) }
            return ColorNotation(red: parts[0], green: parts[1], blue: parts[2])
        }
    }

    private static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func encoded(_ value: Double) -> Double {
        value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    /// The Oklab space of Björn Ottosson.
    private var oklab: (lightness: Double, a: Double, b: Double) {
        let (r, g, b) = (Self.linear(red), Self.linear(green), Self.linear(blue))
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }

    private static func components(lightness: Double, a: Double, b: Double) -> [Double] {
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        return [
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
        ].map(encoded)
    }
}
