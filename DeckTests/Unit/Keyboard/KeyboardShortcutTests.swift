import AppKit
import Carbon
import Testing

@Suite("Keyboard shortcuts")
struct KeyboardShortcutTests {
    private let shortcut = KeyboardShortcut(
        modifiersRawValue: NSEvent.ModifierFlags([.command, .shift]).rawValue, keyCode: UInt16(kVK_ANSI_B), displayKey: "B"
    )

    @Test("A shortcut is its key with exactly its modifiers")
    func matches() {
        #expect(shortcut.matches(keyCode: UInt16(kVK_ANSI_B), modifiers: [.command, .shift]))
        #expect(!shortcut.matches(keyCode: UInt16(kVK_ANSI_V), modifiers: [.command, .shift]))
        #expect(!shortcut.matches(keyCode: UInt16(kVK_ANSI_B), modifiers: .command))
        #expect(!shortcut.matches(keyCode: UInt16(kVK_ANSI_B), modifiers: [.command, .shift, .option]))
    }

    @Test("Caps Lock and the function key are no modifiers of a shortcut")
    func ignoresOtherFlags() {
        #expect(shortcut.matches(keyCode: UInt16(kVK_ANSI_B), modifiers: [.command, .shift, .capsLock, .function]))
        let key = KeyboardShortcut(modifiersRawValue: 0, keyCode: UInt16(kVK_F5), displayKey: "F5")
        #expect(key.matches(keyCode: UInt16(kVK_F5), modifiers: .function))
    }

    @Test("Recorders accept unmodified function keys and leave bare navigation keys alone")
    func recorderKeys() throws {
        func record(_ code: Int, _ chars: String, _ flags: NSEvent.ModifierFlags = []) throws -> KeyboardShortcut.Recording {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: UInt16(code)
            ))
            return KeyboardShortcut.Recording(event)
        }
        for (code, key, label) in [(kVK_F1, NSEvent.SpecialKey.f1, "F1"), (kVK_F2, .f2, "F2"),
                                   (kVK_F12, .f12, "F12"), (kVK_F20, .f20, "F20")] {
            let chars = String(try #require(UnicodeScalar(key.rawValue)))
            let shortcut = KeyboardShortcut(modifiersRawValue: 0, keyCode: UInt16(code), displayKey: label)
            #expect(try record(code, chars, .function) == .shortcut(shortcut))
        }
        for (code, key) in [(kVK_LeftArrow, NSEvent.SpecialKey.leftArrow), (kVK_RightArrow, .rightArrow),
                            (kVK_UpArrow, .upArrow), (kVK_DownArrow, .downArrow)] {
            let chars = String(try #require(UnicodeScalar(key.rawValue)))
            #expect(try record(code, chars, [.function, .numericPad]) == .ignore)
        }
        #expect(try record(kVK_ANSI_B, "b") == .ignore)
        #expect(try record(kVK_ANSI_B, "b", [.command, .shift]) == .shortcut(shortcut))
        #expect(try record(kVK_Delete, "\u{7F}") == .clear)
        #expect(try record(kVK_Return, "\r") == .cancel)
        #expect(try record(kVK_Escape, "\u{1B}") == .cancel)
    }

    @Test("A cleared shortcut matches no key, not even the one whose code is 0, and shows nothing")
    func cleared() {
        #expect(KeyboardShortcut.empty.keyCode == UInt16(kVK_ANSI_A))
        for modifiers in [[], .command, [.command, .shift]] as [NSEvent.ModifierFlags] {
            for code in UInt16(0)...127 {
                #expect(!KeyboardShortcut.empty.matches(keyCode: code, modifiers: modifiers))
            }
        }
        #expect(KeyboardShortcut.empty.displayString.isEmpty)
    }

    @Test("A cleared shortcut is still cleared after it was saved")
    func saving() throws {
        for saved in [shortcut, .empty] {
            #expect(try JSONDecoder().decode(KeyboardShortcut.self, from: JSONEncoder().encode(saved)) == saved)
        }
        #expect(shortcut.displayString == "⇧⌘B")
    }
}
