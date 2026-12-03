// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import SwiftUI

struct TriggerShortcut: Equatable {
    let keyCode: UInt16
    let modifiers: NSEvent.ModifierFlags
    let keyLabel: String

    static let allowedModifierFlags: NSEvent.ModifierFlags = [
        .control,
        .option,
        .shift,
        .command
    ]

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(Self.allowedModifierFlags)
        self.keyLabel = keyLabel
    }

    init(event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(Self.allowedModifierFlags)
        let label = TriggerShortcut.label(for: event.keyCode, characters: event.charactersIgnoringModifiers)
        self.init(keyCode: event.keyCode, modifiers: modifiers, keyLabel: label)
    }

    var displayString: String {
        TriggerShortcut.modifierSymbols(from: modifiers) + keyLabel
    }

    static func == (lhs: TriggerShortcut, rhs: TriggerShortcut) -> Bool {
        lhs.keyCode == rhs.keyCode && lhs.modifiers == rhs.modifiers
    }

    static func label(for keyCode: UInt16, characters: String?) -> String {
        if let special = specialKeyLabels[keyCode] {
            return special
        }

        if let characters, !characters.isEmpty {
            if characters == " " {
                return specialKeyLabels[49] ?? "Space"
            }
            return characters.uppercased()
        }

        return "Key \(keyCode)"
    }

    static func modifierSymbols(from flags: NSEvent.ModifierFlags) -> String {
        var symbols = ""
        if flags.contains(.control) { symbols.append("⌃") }
        if flags.contains(.option) { symbols.append("⌥") }
        if flags.contains(.shift) { symbols.append("⇧") }
        if flags.contains(.command) { symbols.append("⌘") }
        return symbols
    }

    private static let specialKeyLabels: [UInt16: String] = [
        49: "Space",
        36: "Return",
        48: "Tab",
        53: "Esc",
        51: "Delete",
        117: "Forward Delete",
        76: "Enter",
        123: "←",
        124: "→",
        125: "↓",
        126: "↑",
        115: "Home",
        119: "End",
        116: "Page Up",
        121: "Page Down",
        122: "F1",
        120: "F2",
        99: "F3",
        118: "F4",
        96: "F5",
        97: "F6",
        98: "F7",
        100: "F8",
        101: "F9",
        109: "F10",
        103: "F11",
        111: "F12",
        105: "F13",
        107: "F14",
        113: "F15",
        106: "F16",
        64: "F17",
        79: "F18",
        80: "F19",
        90: "F20",
        71: "Clear",
        114: "Help"
    ]
}

enum CardSize: String, CaseIterable {
    case small = "small"
    case medium = "medium"
    case large = "large"
    case extraLarge = "extraLarge"

    var localizedName: String {
        NSLocalizedString("cardSize.\(rawValue)", comment: "")
    }

    var cardWidth: CGFloat {
        switch self {
        case .small: return 100
        case .medium: return 130
        case .large: return 160
        case .extraLarge: return 190
        }
    }

    var cardHeight: CGFloat {
        switch self {
        case .small: return 92
        case .medium: return 120
        case .large: return 148
        case .extraLarge: return 175
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .small: return 40
        case .medium: return 52
        case .large: return 64
        case .extraLarge: return 76
        }
    }

    var letterFontSize: CGFloat {
        switch self {
        case .small: return 11
        case .medium: return 13
        case .large: return 15
        case .extraLarge: return 17
        }
    }

    var orbitRadius: CGFloat {
        switch self {
        case .small: return 140
        case .medium: return 170
        case .large: return 200
        case .extraLarge: return 230
        }
    }

    var iconOffsetX: CGFloat {
        return 0
    }

    var iconOffsetY: CGFloat {
        return 0
    }

    var arcHeight: CGFloat {
        switch self {
        case .small: return 6
        case .medium: return 8
        case .large: return 10
        case .extraLarge: return 12
        }
    }

    /// Window size (must fit the ring and the cards)
    var windowSize: CGFloat {
        switch self {
        case .small: return 500
        case .medium: return 600
        case .large: return 700
        case .extraLarge: return 800
        }
    }
}

struct OrbitConfig {
    // MARK: - Trigger Config

    enum DefaultsKey {
        static let longPressThreshold = "orbit.longPressThreshold"
        static let triggerModifier = "orbit.triggerModifier"
        static let customShortcutKeyCode = "orbit.customShortcutKeyCode"
        static let customShortcutModifiers = "orbit.customShortcutModifiers"
        static let customShortcutKeyLabel = "orbit.customShortcutKeyLabel"
        static let cardSize = "orbit.cardSize"
        static let lockRingToScreenCenter = "orbit.lockRingToScreenCenter"
        static let lockRingItemsUpright = "orbit.lockRingItemsUpright"
        static let clipboardRingUsesLiquidGlass = "orbit.clipboardRingUsesLiquidGlass"
    }

    /// Long-press trigger threshold (milliseconds)
    static let defaultLongPressThreshold: TimeInterval = 150

    static var longPressThreshold: TimeInterval {
        get {
            let stored = UserDefaults.standard.double(forKey: DefaultsKey.longPressThreshold)
            return stored > 0 ? stored : defaultLongPressThreshold
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.longPressThreshold)
        }
    }

    static var triggerModifier: TriggerModifier {
        get {
            let stored = UserDefaults.standard.string(forKey: DefaultsKey.triggerModifier)
            return TriggerModifier(rawValue: stored ?? "") ?? .option
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: DefaultsKey.triggerModifier)
        }
    }

    static var customShortcut: TriggerShortcut? {
        get {
            guard let keyCodeNumber = UserDefaults.standard.object(forKey: DefaultsKey.customShortcutKeyCode) as? NSNumber,
                  let modifierNumber = UserDefaults.standard.object(forKey: DefaultsKey.customShortcutModifiers) as? NSNumber
            else {
                return nil
            }
            let keyCode = UInt16(keyCodeNumber.uint16Value)
            let modifiers = NSEvent.ModifierFlags(rawValue: modifierNumber.uintValue)
            let label = UserDefaults.standard.string(forKey: DefaultsKey.customShortcutKeyLabel)
                ?? TriggerShortcut.label(for: keyCode, characters: nil)
            return TriggerShortcut(keyCode: keyCode, modifiers: modifiers, keyLabel: label)
        }
        set {
            if let newValue {
                UserDefaults.standard.set(Int(newValue.keyCode), forKey: DefaultsKey.customShortcutKeyCode)
                UserDefaults.standard.set(newValue.modifiers.rawValue, forKey: DefaultsKey.customShortcutModifiers)
                UserDefaults.standard.set(newValue.keyLabel, forKey: DefaultsKey.customShortcutKeyLabel)
            } else {
                UserDefaults.standard.removeObject(forKey: DefaultsKey.customShortcutKeyCode)
                UserDefaults.standard.removeObject(forKey: DefaultsKey.customShortcutModifiers)
                UserDefaults.standard.removeObject(forKey: DefaultsKey.customShortcutKeyLabel)
            }
        }
    }

    static var hasCustomShortcut: Bool {
        customShortcut != nil
    }

    static var isLongPressEnabled: Bool {
        triggerModifier != .disabled
    }

    static func triggerHelpText(longPressKey: String, customKey: String, disabledKey: String) -> String {
        if let shortcut = customShortcut {
            return String(format: NSLocalizedString(customKey, comment: ""), shortcut.displayString)
        }
        if triggerModifier == .disabled {
            return NSLocalizedString(disabledKey, comment: "")
        }
        return String(format: NSLocalizedString(longPressKey, comment: ""), triggerModifier.symbol)
    }

    static var cardSize: CardSize {
        get {
            let stored = UserDefaults.standard.string(forKey: DefaultsKey.cardSize)
            return CardSize(rawValue: stored ?? "") ?? .medium
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: DefaultsKey.cardSize)
        }
    }

    static var lockRingToScreenCenter: Bool {
        get {
            UserDefaults.standard.bool(forKey: DefaultsKey.lockRingToScreenCenter)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.lockRingToScreenCenter)
        }
    }

    /// Whether card content stays upright on the ring
    static var lockRingItemsUpright: Bool {
        get {
            UserDefaults.standard.bool(forKey: DefaultsKey.lockRingItemsUpright)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.lockRingItemsUpright)
        }
    }

    static var clipboardRingUsesLiquidGlass: Bool {
        get {
            UserDefaults.standard.bool(forKey: DefaultsKey.clipboardRingUsesLiquidGlass)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.clipboardRingUsesLiquidGlass)
        }
    }

    enum CardMaterial: String, CaseIterable, Identifiable {
        case system = "system"
        case white = "white"
        case black = "black"
        case liquidGlass = "liquidGlass"

        var id: String { rawValue }

        var localizedName: String {
            NSLocalizedString("cardMaterial.\(rawValue)", comment: "")
        }
    }

    static var isLiquidGlassAvailable: Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }

    static var availableCardMaterials: [CardMaterial] {
        guard isLiquidGlassAvailable else {
            return CardMaterial.allCases.filter { $0 != .liquidGlass }
        }
        return CardMaterial.allCases
    }

    static var cardMaterial: CardMaterial {
        get {
            let stored = UserDefaults.standard.string(forKey: "orbit.cardMaterial")
            let material = CardMaterial(rawValue: stored ?? "") ?? .system
            if material == .liquidGlass, !isLiquidGlassAvailable {
                return .system
            }
            return material
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "orbit.cardMaterial")
        }
    }

    static var innerRadius: CGFloat = 80

    static var outerRadius: CGFloat = 180

    static var iconSize: CGFloat = 52

    /// Start angle (degrees; 0 is right, clockwise)
    static var startAngle: Double = -120

    /// End angle (degrees); leaves a C-shaped opening
    static var endAngle: Double = 120

    static var cardGap: Double = 2

    static var maxVisibleCards: Int = 12

    /// Total expand animation duration (seconds)
    static var expandDuration: TimeInterval = 0.25

    static var collapseDuration: TimeInterval = 0.15

    static var selectionDuration: TimeInterval = 0.1

    /// Per-card delay while fanning out
    static var cardStaggerDelay: TimeInterval = 0.02

    static var cardBackgroundColor: Color = Color(white: 0.25)

    static var cardHighlightColor: Color = Color(white: 0.35)

    static var cardEdgeColor: Color = Color(white: 0.15)

    static var selectedCardColor: Color = Color(white: 0.4)

    static var textColor: Color = Color(white: 0.9)

    static var secondaryTextColor: Color = Color(white: 0.6)

    static var enableLetterCycling: Bool = true

    static var blackHoleSize: CGFloat = 80

    /// Black hole activation radius (shakes when a card center is closer to the window center than this)
    static var blackHoleActivationRadius: CGFloat = 60

    static var blackHoleGlowColor: Color = Color(red: 1.0, green: 0.75, blue: 0.3)

    /// Dissolve duration (seconds)
    static var dissolveDuration: TimeInterval = 0.8

    static var dissolveParticleCount: Int = 80

    /// Grace period for quitting (seconds); force quit after timeout
    static var terminateGracePeriod: TimeInterval = 2.0

    /// Wait time before AirDrop turns into the black hole (seconds)
    static var airDropToBlackHoleDelay: TimeInterval = 1.5

    /// Center region radius (dropping files here triggers the action)
    static var centerDropRadius: CGFloat = 80
}
