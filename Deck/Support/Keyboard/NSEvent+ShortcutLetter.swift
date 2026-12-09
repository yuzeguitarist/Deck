// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon.HIToolbox

extension NSEvent {
    /// The letter of a shortcut as printed on the key, so that ⌘A is ⌘A on AZERTY and QWERTZ keyboards too.
    /// Layouts without Latin letters, such as Russian or Greek, give the letter of the key on a US keyboard.
    var shortcutLetter: Character? {
        if let typed = charactersIgnoringModifiers?.lowercased(), typed.count == 1, let letter = typed.first,
           letter.isASCII, letter.isLetter {
            return letter
        }
        return Self.usLetters[Int(keyCode)]
    }

    private static let usLetters: [Int: Character] = [
        kVK_ANSI_A: "a", kVK_ANSI_B: "b", kVK_ANSI_C: "c", kVK_ANSI_D: "d", kVK_ANSI_E: "e", kVK_ANSI_F: "f",
        kVK_ANSI_G: "g", kVK_ANSI_H: "h", kVK_ANSI_I: "i", kVK_ANSI_J: "j", kVK_ANSI_K: "k", kVK_ANSI_L: "l",
        kVK_ANSI_M: "m", kVK_ANSI_N: "n", kVK_ANSI_O: "o", kVK_ANSI_P: "p", kVK_ANSI_Q: "q", kVK_ANSI_R: "r",
        kVK_ANSI_S: "s", kVK_ANSI_T: "t", kVK_ANSI_U: "u", kVK_ANSI_V: "v", kVK_ANSI_W: "w", kVK_ANSI_X: "x",
        kVK_ANSI_Y: "y", kVK_ANSI_Z: "z",
    ]
}
