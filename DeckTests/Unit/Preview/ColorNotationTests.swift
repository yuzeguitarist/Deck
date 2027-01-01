// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Testing

@Suite("Color notations")
struct ColorNotationTests {
    private func color(_ hex: UInt32, alpha: Double = 1) -> ColorNotation {
        .init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: alpha)
    }

    /// Reference values of CSS Color 4 and of browsers.
    @Test("Known colors have their known values", arguments: [
        (UInt32(0xFF0000), "rgb(255, 0, 0)", "hsl(0, 100%, 50%)", "0°, 100%, 100%", "oklch(62.8% 0.258 29.2)"),
        (0x00FF00, "rgb(0, 255, 0)", "hsl(120, 100%, 50%)", "120°, 100%, 100%", "oklch(86.6% 0.295 142.5)"),
        (0x0000FF, "rgb(0, 0, 255)", "hsl(240, 100%, 50%)", "240°, 100%, 100%", "oklch(45.2% 0.313 264.1)"),
        (0xFFFFFF, "rgb(255, 255, 255)", "hsl(0, 0%, 100%)", "0°, 0%, 100%", "oklch(100.0% 0.000 0.0)"),
        (0x000000, "rgb(0, 0, 0)", "hsl(0, 0%, 0%)", "0°, 0%, 0%", "oklch(0.0% 0.000 0.0)"),
        (0x663399, "rgb(102, 51, 153)", "hsl(270, 50%, 40%)", "270°, 67%, 60%", "oklch(44.0% 0.160 303.4)"),
    ])
    func knownColors(hex: UInt32, rgb: String, hsl: String, hsb: String, oklch: String) {
        let color = color(hex)
        #expect(color.rgb == rgb)
        #expect(color.hsl == hsl)
        #expect(color.hsb == hsb)
        #expect(color.oklch == oklch)
    }

    @Test("A translucent color keeps its opacity in every notation")
    func opacity() {
        let color = color(0x336699, alpha: 0.5)
        #expect(color.hex == "#33669980")
        #expect(color.rgb == "rgba(51, 102, 153, 50%)")
        #expect(color.oklch.hasSuffix(" / 50%)"))
        #expect(color.swiftUI == "Color(red: 0.200, green: 0.400, blue: 0.600, opacity: 0.500)")
    }

    @Test("Contrast follows WCAG 2")
    func contrast() {
        #expect(abs(ColorNotation.white.contrast(with: .black) - 21) < 0.001)
        #expect(abs(color(0x767676).contrast(with: .white) - 4.54) < 0.01)
    }

    @Test("Tones go from light to dark", arguments: [UInt32(0x2F8CFF), 0xFFCC00, 0x808080, 0x10FF40])
    func tones(hex: UInt32) {
        let tones = color(hex).tones(count: 9)
        #expect(tones.count == 9)
        for (lighter, darker) in zip(tones, tones.dropFirst()) { #expect(lighter.luminance > darker.luminance) }
    }
}
