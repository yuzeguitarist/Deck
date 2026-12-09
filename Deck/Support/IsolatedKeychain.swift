// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import Foundation

/// Stands in for the Keychain in isolated debug runs, which neither read nor change real items.
nonisolated enum IsolatedKeychain {
    struct Locked: Error {}

    nonisolated(unsafe) private static var items: [String: Data] = [:]
    nonisolated(unsafe) private static var isLocked = false
    private static let lock = NSLock()

    /// Nil also while it is locked, as a read that fails.
    static subscript(account: String) -> Data? {
        get { lock.withLock { isLocked ? nil : items[account] } }
        set { lock.withLock { items[account] = newValue } }
    }

    /// Nothing can be read while it is locked, as from the Keychain of a Mac that has not been unlocked since it
    /// started.
    static func setLocked(_ isLocked: Bool) { lock.withLock { self.isLocked = isLocked } }

    /// Nil when there is no such item. Throws while it is locked.
    static func read(_ account: String) throws -> Data? {
        try lock.withLock {
            guard !isLocked else { throw Locked() }
            return items[account]
        }
    }
}
#endif
