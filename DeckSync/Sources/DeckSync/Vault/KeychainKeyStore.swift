// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation
import Security

public struct KeychainError: Error {
    public let status: OSStatus
}

/// Keeps vault keys in iCloud Keychain. It is end-to-end encrypted, so Apple cannot read the
/// keys, and with them nothing that Deck puts into iCloud.
///
/// Every key is an item of its own under its own id and is never changed. Two devices that
/// make a key at the same time therefore cannot overwrite each other. A key is removed when nothing is
/// sealed with it any more.
public struct KeychainKeyStore: KeyStore {
    private let service: String
    private let group: String?
    private let synchronizes: Bool

    /// - Parameter group: The access group that the Mac app, the iPhone app and its extensions
    ///   share. All of them belong to one team.
    public init(service: String = "com.yuzeguitar.deck.vault", group: String?, synchronizes: Bool = true) {
        self.service = service
        self.group = group
        self.synchronizes = synchronizes
    }

    private var query: [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrSynchronizable: synchronizes ? kCFBooleanTrue as Any : kCFBooleanFalse as Any,
            kSecUseDataProtectionKeychain: true,
        ]
        if let group { query[kSecAttrAccessGroup] = group }
        return query
    }

    public func keys() throws -> [VaultKey] {
        var query = query
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnAttributes] = true
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[CFString: Any]] else { throw KeychainError(status: status) }
        return items.compactMap { item in
            guard let bytes = item[kSecValueData] as? Data, let key = VaultKey(bytes: bytes),
                item[kSecAttrAccount] as? String == key.id
            else { return nil }
            return key
        }
    }

    public func remove(_ id: VaultKey.ID) throws {
        var item = query
        item[kSecAttrAccount] = id
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    public func add(_ key: VaultKey) throws {
        var item = query
        item[kSecAttrAccount] = key.id
        item[kSecValueData] = key.bytes
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw KeychainError(status: status) }
    }
}
