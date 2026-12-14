// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Carbon

enum KeyCode {
    static let a: UInt16 = UInt16(kVK_ANSI_A)
    static let b: UInt16 = UInt16(kVK_ANSI_B)
    static let e: UInt16 = UInt16(kVK_ANSI_E)
    static let c: UInt16 = UInt16(kVK_ANSI_C)
    static let f: UInt16 = UInt16(kVK_ANSI_F)
    static let h: UInt16 = UInt16(kVK_ANSI_H)
    static let l: UInt16 = UInt16(kVK_ANSI_L)
    static let n: UInt16 = UInt16(kVK_ANSI_N)
    static let v: UInt16 = UInt16(kVK_ANSI_V)
    static let p: UInt16 = UInt16(kVK_ANSI_P)
    static let q: UInt16 = UInt16(kVK_ANSI_Q)
    static let u: UInt16 = UInt16(kVK_ANSI_U)
    
    static let escape: UInt16 = UInt16(kVK_Escape)
    static let delete: UInt16 = UInt16(kVK_Delete)
    static let forwardDelete: UInt16 = UInt16(kVK_ForwardDelete)
    static let tab: UInt16 = UInt16(kVK_Tab)
    static let `return`: UInt16 = UInt16(kVK_Return)
    static let keypadEnter: UInt16 = UInt16(kVK_ANSI_KeypadEnter)
    static let space: UInt16 = UInt16(kVK_Space)
    static let comma: UInt16 = UInt16(kVK_ANSI_Comma)
    
    static let leftArrow: UInt16 = UInt16(kVK_LeftArrow)
    static let rightArrow: UInt16 = UInt16(kVK_RightArrow)
    static let upArrow: UInt16 = UInt16(kVK_UpArrow)
    static let downArrow: UInt16 = UInt16(kVK_DownArrow)
    
    static let key1: UInt16 = UInt16(kVK_ANSI_1)
    static let key2: UInt16 = UInt16(kVK_ANSI_2)
    static let key3: UInt16 = UInt16(kVK_ANSI_3)
    static let key4: UInt16 = UInt16(kVK_ANSI_4)
    static let key5: UInt16 = UInt16(kVK_ANSI_5)
    static let key6: UInt16 = UInt16(kVK_ANSI_6)
    static let key7: UInt16 = UInt16(kVK_ANSI_7)
    static let key8: UInt16 = UInt16(kVK_ANSI_8)
    static let key9: UInt16 = UInt16(kVK_ANSI_9)
    static let key0: UInt16 = UInt16(kVK_ANSI_0)

    static let j: UInt16 = UInt16(kVK_ANSI_J)
    static let k: UInt16 = UInt16(kVK_ANSI_K)
    static let x: UInt16 = UInt16(kVK_ANSI_X)
    static let y: UInt16 = UInt16(kVK_ANSI_Y)
    static let d: UInt16 = UInt16(kVK_ANSI_D)
    static let slash: UInt16 = UInt16(kVK_ANSI_Slash)
    
    static let specialKeyMap: [UInt16: String] = [
        0x33: "⌫", 0x75: "⌦", 0x24: "↩", 0x4C: "⌅",
        0x31: "Space", 0x30: "⇥",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5",
        0x61: "F6", 0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10",
        0x67: "F11", 0x6F: "F12"
    ]
    
    static func displayString(for keyCode: UInt16, characters: String?) -> String {
        if let special = specialKeyMap[keyCode] {
            return special
        }
        return characters?.uppercased() ?? ""
    }

    /// Carbon `UCKeyTranslate` modifier state for Command-mapped shortcuts (resolves Dvorak–QWERTY ⌘ properly).
    static let commandModifierKeyState: UInt32 = UInt32((cmdKey >> 8) & 0xFF)

    /// Resolves the virtual key code that produces `letter` in the current ASCII-capable keyboard layout
    /// under `modifierKeyState` (supporting Dvorak, Dvorak–QWERTY ⌘, and Colemak while preserving a QWERTY
    /// fast-path). Must be called on the main thread.
    static func virtualKeyCode(
        forASCIILetter letter: Character,
        modifierKeyState: UInt32 = 0,
        fallback: UInt16
    ) -> UInt16 {
        guard let targetScalar = letter.lowercased().unicodeScalars.first, targetScalar.isASCII else {
            return fallback
        }
        guard let inputSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawLayoutData = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else {
            return fallback
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(rawLayoutData).takeUnretainedValue()
        guard let bytePtr = CFDataGetBytePtr(layoutData) else {
            return fallback
        }
        let keyboardType = UInt32(LMGetKbdType())
        let targetValue = UInt16(targetScalar.value)

        return withExtendedLifetime(inputSource) {
            withExtendedLifetime(layoutData) {
                bytePtr.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layoutPtr in
                    func matches(code: UInt16) -> Bool {
                        var deadKeyState: UInt32 = 0
                        var chars = [UniChar](repeating: 0, count: 4)
                        var actualLength: Int = 0
                        let status = UCKeyTranslate(
                            layoutPtr,
                            code,
                            UInt16(kUCKeyActionDown),
                            modifierKeyState,
                            keyboardType,
                            OptionBits(kUCKeyTranslateNoDeadKeysBit),
                            &deadKeyState,
                            chars.count,
                            &actualLength,
                            &chars
                        )
                        guard status == noErr, actualLength == 1 else { return false }
                        let translated = chars[0]
                        // Normalize ASCII uppercase A-Z to lowercase a-z.
                        let lower = (translated >= 65 && translated <= 90) ? (translated + 32) : translated
                        return lower == targetValue
                    }

                    // O(1) fast path for QWERTY / AZERTY / QWERTZ / Russian / CJK layouts.
                    if matches(code: fallback) {
                        return fallback
                    }
                    for code: UInt16 in 0..<128 where code != fallback {
                        if matches(code: code) {
                            return code
                        }
                    }
                    return fallback
                }
            }
        }
    }
}
