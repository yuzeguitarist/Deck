// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import Foundation

/// Stands in for the Keychain in isolated debug runs, which neither read nor change real items.
nonisolated enum IsolatedKeychain {
    nonisolated(unsafe) private static var items: [String: Data] = [:]
    private static let lock = NSLock()

    static subscript(account: String) -> Data? {
        get { lock.withLock { items[account] } }
        set { lock.withLock { items[account] = newValue } }
    }
}
#endif
