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
