// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation
import Security

/// Where a device keeps what belongs to it alone: the keys that show who it is, the key that it shares
/// with devices it was paired with, and secrets for the next connection. Nothing of it is synced, and it
/// does not come back on another device with a backup.
public protocol SecretStore: Sendable {
    func read(_ name: String) throws -> Data?
    /// Nil removes it.
    func write(_ name: String, _ data: Data?) throws
}

/// The Keychain of this device.
public struct KeychainSecrets: SecretStore {
    private let service: String
    private let group: String?
    private let usesDataProtection: Bool

    /// - Parameter usesDataProtection: False for the login keychain of a Mac. An app there has the data
    ///   protection keychain only with a provisioning profile.
    public init(service: String = "com.yuzeguitar.deck.device-secrets", group: String? = nil, usesDataProtection: Bool = true) {
        self.service = service
        self.group = group
        self.usesDataProtection = usesDataProtection
    }

    private func item(_ name: String) -> [CFString: Any] {
        var item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name, kSecAttrSynchronizable: false,
            kSecUseDataProtectionKeychain: usesDataProtection,
        ]
        if let group { item[kSecAttrAccessGroup] = group }
        return item
    }

    public func read(_ name: String) throws -> Data? {
        var query = item(name)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return data
    }

    public func write(_ name: String, _ data: Data?) throws {
        guard let data else {
            let status = SecItemDelete(item(name) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        // In one step: the app may end at any point.
        let new: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(item(name) as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item(name).merging(new) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}
