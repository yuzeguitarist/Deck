// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// How one piece of work stores values in the history: as they are, or sealed with the key. It has the key from the start to the
/// end, so that a screen that locks meanwhile cannot leave it half done.
nonisolated struct HistoryCipher: Sendable {
    /// Nil while security mode is off.
    let key: SymmetricKey?

    /// For work that cannot suspend. Nil if security mode is on and the memory has no key.
    static var inMemory: HistoryCipher? {
        guard DeckUserDefaults.securityModeEnabled else { return HistoryCipher(key: nil) }
        return SecurityService.historyKey.key.map(HistoryCipher.init)
    }

    var isEncrypting: Bool { key != nil }

    /// False once security mode was turned on or off. Then nothing more is written: a plain value would stay readable, and a sealed
    /// one would lose its key.
    var isCurrent: Bool { isEncrypting == DeckUserDefaults.securityModeEnabled }

    func seal(_ data: Data) -> Data? {
        guard let key else { return data }
        return SecurityService.encryptWithKey(data, using: key)
    }

    /// The text of a column has the sealed bytes as Base64.
    func seal(_ text: String) -> String? {
        guard let key else { return text }
        return SecurityService.encryptWithKey(Data(text.utf8), using: key)?.base64EncodedString()
    }

    /// Nil without the key: what is stored is no content, and would be sealed once more when it is saved. What the key does not
    /// open is given as it is, because older versions left plain values in encrypted histories.
    static func open(_ data: Data, isSealed: Bool, with key: SymmetricKey?) -> Data? {
        guard isSealed else { return data }
        return key.map { SecurityService.decryptWithKeySilently(data, using: $0) ?? data }
    }

    static func open(_ text: String, isSealed: Bool, with key: SymmetricKey?) -> String? {
        guard isSealed else { return text }
        guard let key else { return nil }
        guard let sealed = Data(base64Encoded: text), let data = SecurityService.decryptWithKeySilently(sealed, using: key) else { return text }
        return String(data: data, encoding: .utf8) ?? text
    }

    /// Sealed text is Base64 of at least a nonce and a tag, also when the text is empty.
    static func looksSealed(_ text: String) -> Bool { (Data(base64Encoded: text)?.count ?? 0) >= 28 }

    /// Whether a row is sealed, by its text and its data. Its mark alone does not tell: up to 1.1.4, what could not be encrypted was
    /// saved plain and marked all the same. Nil if the row is sealed with another key or damaged.
    static func isSealed(text: String, data: Data, isMarked: Bool, with key: SymmetricKey) -> Bool? {
        if let sealed = Data(base64Encoded: text), SecurityService.decryptWithKeySilently(sealed, using: key) != nil { return true }
        // A plain hash or token can look sealed. Its data tells: sealed data is random, and 28 random bytes are hardly ever valid text.
        return isMarked && looksSealed(text) && String(data: data, encoding: .utf8) == nil ? nil : false
    }
}
