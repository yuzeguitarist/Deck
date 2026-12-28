// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import Security
import Testing

/// What the login keychain of macOS really does with the items of a key. It runs on the machines of CI only: on the Mac of a
/// person, macOS may ask them.
@Suite("Login keychain", .enabled(if: ProcessInfo.processInfo.environment["DECK_TEST_KEYCHAIN"] != nil), .timeLimit(.minutes(1)))
nonisolated struct LoginKeychainTests {
    private static func key(_ number: UInt8) -> SymmetricKey { SymmetricKey(data: Data(repeating: number, count: 32)) }

    private let service = "com.yuzeguitar.Deck.tests.\(UUID().uuidString)"
    private var items: KeychainKeyItems { .loginKeychain(service: service, account: "key", team: "TEAM") }

    private func value<Value>(_ answer: KeychainAnswer<Value>) throws -> Value? {
        switch answer {
        case .found(let value): return value
        case .missing: return nil
        case .failed(let status): throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    /// As Deck up to 1.4.9 stores another passphrase: in the item that is there.
    private func changeOriginal(to key: SymmetricKey) -> OSStatus {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "key"]
        return SecItemUpdate(query as CFDictionary, [kSecValueData: key.withUnsafeBytes { Data($0) }] as CFDictionary)
    }

    @Test("Every item is written, read, changed and removed as the source expects")
    func everyItem() throws {
        let items = items
        defer {
            items.removeOriginal()
            items.removeOwn()
        }
        for isThere in [try value(items.stamp()) != nil, try value(items.original()) != nil, try value(items.own()) != nil, try value(items.ownMark()) != nil] {
            #expect(!isThere)
        }

        #expect(items.addOriginal(Self.key(1)) == errSecSuccess)
        #expect(items.addOriginal(Self.key(2)) == errSecDuplicateItem)
        #expect(try value(items.original()) == Self.key(1))
        let stamp = try #require(try value(items.stamp()))
        #expect(try value(items.stamp()) == stamp)

        for key in [Self.key(1), nil, Self.key(3)] {
            #expect(items.saveOwn(key, stamp) == errSecSuccess)
            let own = try #require(try value(items.own()))
            let mark = try #require(try value(items.ownMark()))
            #expect(own.key == key && own.stamp == stamp)
            #expect(mark.hasKey == (key != nil) && mark.stamp == stamp)
        }

        items.removeOwn()
        #expect(try value(items.own()) == nil)
        #expect(try value(items.ownMark()) == nil)
        items.removeOriginal()
        #expect(try value(items.stamp()) == nil)
    }

    @Test("A key that an older Deck put into the same item is found")
    func changedInPlace() async throws {
        let items = items
        defer {
            items.removeOriginal()
            items.removeOwn()
        }
        #expect(items.addOriginal(Self.key(1)) == errSecSuccess)
        let source = KeychainKeySource(items: items)
        #expect(await source.load() == .success(Self.key(1)))
        #expect(try value(items.own())?.key == Self.key(1))
        // The dates of items count seconds.
        try await Task.sleep(for: .seconds(1.1))
        #expect(changeOriginal(to: Self.key(2)) == errSecSuccess)
        source.forget()
        #expect(await source.load() == .success(Self.key(2)))
        #expect(await source.hasKey())
        #expect(await source.replace(with: nil))
        #expect(await source.load() == .success(nil))
        #expect(await !source.hasKey())
    }
}
