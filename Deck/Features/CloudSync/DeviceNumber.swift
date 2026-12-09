// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Security

/// The number of this Mac among the person's devices. It is in the Keychain for this Mac alone, so
/// that a Mac that is set up from another one gets a new number.
nonisolated enum DeviceNumber {
    struct Failure: Error { let status: OSStatus }

    private static var identity: [CFString: Any] { [
        kSecClass: kSecClassGenericPassword, kSecAttrService: "com.yuzeguitar.deck.sync", kSecAttrAccount: "device",
        kSecUseDataProtectionKeychain: true
    ] }

    static func current() throws -> UInt64 {
        #if DEBUG
        // Isolated runs and builds without a signature have no Keychain.
        if MemOptIsolation.isActive || !CloudSyncService.usesICloud {
            let number = IsolatedKeychain["device"].flatMap(decode) ?? UInt64.random(in: 1...UInt64.max)
            IsolatedKeychain["device"] = encode(number)
            return number
        }
        #endif
        if let number = try load() { return number }
        let number = UInt64.random(in: 1...UInt64.max)
        let item = identity.merging([
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecAttrSynchronizable: false, kSecValueData: encode(number)
        ]) { $1 }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
        return number
    }

    private static func load() throws -> UInt64? {
        var result: CFTypeRef?
        let query = identity.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecSuccess: return (result as? Data).flatMap(decode)
        case errSecItemNotFound: return nil
        case let status: throw Failure(status: status)
        }
    }

    private static func encode(_ number: UInt64) -> Data { withUnsafeBytes(of: number.bigEndian) { Data($0) } }

    private static func decode(_ data: Data) -> UInt64? {
        data.count == 8 ? data.reduce(0) { $0 << 8 | UInt64($1) } : nil
    }
}
