import Foundation
import Security
import Testing

/// AI memories stay readable when the Keychain does not hand out their key.
@Suite("Key of AI memory")
struct AIMemoryKeySourceTests {
    /// Stands in for the Keychain item that holds the key.
    final class Keychain {
        var stored: Data?
        var refusal: OSStatus?
        var saves = 0

        init(stored: Data?, refusal: OSStatus? = nil) {
            self.stored = stored
            self.refusal = refusal
        }

        func read() -> AIMemoryKeyRead {
            if let refusal { return .failed(refusal) }
            return stored.map { .found($0) } ?? .notFound
        }

        func save(_ data: Data) -> Bool {
            saves += 1
            stored = data
            return true
        }

        func source(newKey: Data) -> AIMemoryKeySource {
            AIMemoryKeySource(read: read, save: save, makeKey: { newKey })
        }
    }

    let oldKey = Data(repeating: 1, count: 32)
    let newKey = Data(repeating: 2, count: 32)

    @Test(
        "A refused read leaves the stored key untouched for the rest of the run",
        arguments: [errSecAuthFailed, errSecUserCanceled, errSecInteractionNotAllowed]
    )
    func refusedRead(status: OSStatus) {
        let keychain = Keychain(stored: oldKey, refusal: status)
        let source = keychain.source(newKey: newKey)

        #expect(source.key() == nil)
        #expect(keychain.stored == oldKey)
        #expect(keychain.saves == 0)

        // Memory stays off for the run even when a later prompt is allowed: memories read
        // as empty after the refusal must not be written over the stored ones.
        keychain.refusal = nil
        #expect(source.key() == nil)
        #expect(keychain.stored == oldKey)
        #expect(keychain.saves == 0)
    }

    @Test("A missing key is made and stored once")
    func missingKey() {
        let keychain = Keychain(stored: nil)
        let source = keychain.source(newKey: newKey)

        #expect(source.key() == newKey)
        #expect(keychain.stored == newKey)
        #expect(source.key() == newKey)
        #expect(keychain.saves == 1)
    }

    @Test("A stored key is handed out as it is")
    func storedKey() {
        let keychain = Keychain(stored: oldKey)
        let source = keychain.source(newKey: newKey)

        #expect(source.key() == oldKey)
        #expect(keychain.saves == 0)
    }
}
