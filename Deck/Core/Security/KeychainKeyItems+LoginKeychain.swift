// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import Security

extension KeychainKeyItems {
    /// A key of the login keychain, which goes along to another Mac. The data protection keychain does not, and the history could
    /// not be read there.
    ///
    /// The original is never changed: if another team made it, that brings up a question that no query option prevents. macOS
    /// deletes an item only for an app in the place of the one that made it, but lets a team change its items from anywhere.
    /// Older versions of Deck change the passphrase in its item, which keeps the creation date.
    nonisolated static func loginKeychain(service: String, account: String, team: String? = teamIdentifier) -> KeychainKeyItems {
        let ownAccount = team.map { "\(account).\($0)" }

        @Sendable func item(_ account: String) -> [CFString: Any] {
            [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        }

        @Sendable func read<Value: Sendable>(
            _ account: String, returning wanted: [CFString], _ value: ([CFString: Any]) -> Value?
        ) -> KeychainAnswer<Value> {
            var query = item(account)
            query[kSecMatchLimit] = kSecMatchLimitOne
            for key in wanted { query[key] = true }
            var result: CFTypeRef?
            switch SecItemCopyMatching(query as CFDictionary, &result) {
            case errSecSuccess: return (result as? [CFString: Any]).flatMap(value).map { .found($0) } ?? .failed(errSecDecode)
            case errSecItemNotFound: return .missing
            case let status: return .failed(status)
            }
        }

        // Takes the place of a key that is given up. macOS reports success for a change to an empty value and keeps the old one.
        let noKey = Data([0])

        /// Whether there is a key, and the stamp of its original, as `saveOwn` writes them.
        @Sendable func mark(_ item: [CFString: Any]) -> (hasKey: Bool, stamp: Data)? {
            guard let mark = item[kSecAttrGeneric] as? Data, let hasKey = mark.first else { return nil }
            return (hasKey == 1, Data(mark.dropFirst()))
        }

        @Sendable func saveOwn(_ key: SymmetricKey?, _ stamp: Data) -> OSStatus {
            guard let ownAccount else { return errSecUnimplemented }
            let content: [CFString: Any] = [
                kSecValueData: key?.withUnsafeBytes { Data($0) } ?? noKey, kSecAttrGeneric: Data([key == nil ? 0 : 1]) + stamp
            ]
            let status = SecItemUpdate(item(ownAccount) as CFDictionary, content as CFDictionary)
            guard status == errSecItemNotFound else { return status }
            return SecItemAdd(item(ownAccount).merging(content) { $1 } as CFDictionary, nil)
        }

        return KeychainKeyItems(
            stamp: {
                read(account, returning: [kSecReturnAttributes]) {
                    ($0[kSecAttrModificationDate] as? Date).map { Data("\($0.timeIntervalSince1970)".utf8) }
                }
            },
            original: {
                read(account, returning: [kSecReturnAttributes, kSecReturnData]) {
                    ($0[kSecValueData] as? Data).map { SymmetricKey(data: $0) }
                }
            },
            addOriginal: { key in
                SecItemAdd(item(account).merging([kSecValueData: key.withUnsafeBytes { Data($0) }]) { $1 } as CFDictionary, nil)
            },
            own: {
                // An ad hoc signature is another one with every build, so that an item would bring up more questions than it saves.
                guard let ownAccount else { return .missing }
                return read(ownAccount, returning: [kSecReturnAttributes, kSecReturnData]) {
                    guard let value = $0[kSecValueData] as? Data, let mark = mark($0) else { return nil }
                    return (mark.hasKey ? SymmetricKey(data: value) : nil, mark.stamp)
                }
            },
            ownMark: { ownAccount.map { read($0, returning: [kSecReturnAttributes], mark) } ?? .missing },
            saveOwn: saveOwn,
            removeOriginal: { SecItemDelete(item(account) as CFDictionary) },
            removeOwn: {
                guard let ownAccount else { return }
                _ = saveOwn(nil, Data("none".utf8))
                SecItemDelete(item(ownAccount) as CFDictionary)
            }
        )
    }

    /// The team that signed this build. Nil for an ad hoc signature.
    nonisolated static let teamIdentifier: String? = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess
        else { return nil }
        return (information as? [CFString: Any])?[kSecCodeInfoTeamIdentifier] as? String
    }()
}
