// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import CryptoKit
import Foundation
import Security

/// Stands in for the Keychain in isolated debug runs, which neither read nor change real items.
nonisolated enum IsolatedKeychain {
    struct Locked: Error {}

    nonisolated(unsafe) private static var items: [String: Data] = [:]
    nonisolated(unsafe) private static var isLocked = false
    nonisolated(unsafe) private static var person: @Sendable () -> Bool = { true }
    nonisolated(unsafe) private static var questionCount = 0
    private static let lock = NSLock()

    /// Nil also while it is locked, as a read that fails.
    static subscript(account: String) -> Data? {
        get { lock.withLock { isLocked ? nil : items[account] } }
        set { lock.withLock { items[account] = newValue } }
    }

    /// Nothing can be read while it is locked, as from the Keychain of a Mac that has not been unlocked since it
    /// started.
    static func setLocked(_ isLocked: Bool) { lock.withLock { self.isLocked = isLocked } }

    /// Answers the questions of macOS about keys, and may take its time.
    static func setPerson(_ person: @escaping @Sendable () -> Bool) { lock.withLock { self.person = person } }

    static var questions: Int { lock.withLock { questionCount } }

    /// Whether the person allows this reading of a key.
    static func ask() -> Bool {
        lock.withLock {
            questionCount += 1
            return person
        }()
    }

    /// Nil when there is no such item. Throws while it is locked.
    static func read(_ account: String) throws -> Data? {
        try lock.withLock {
            guard !isLocked else { throw Locked() }
            return items[account]
        }
    }
}

extension KeychainKeyItems {
    /// Isolated runs do not touch the Keychain. An original is one of another team unless this run made it.
    nonisolated static func isolated(_ account: String) -> KeychainKeyItems {
        let (ownAccount, isOurs) = (account + ".own", account + ".is-ours")
        @Sendable func read<Value: Sendable>(_ account: String, _ value: (Data) -> Value) -> KeychainAnswer<Value> {
            do {
                return try IsolatedKeychain.read(account).map { .found(value($0)) } ?? .missing
            } catch {
                return .failed(errSecInteractionNotAllowed)
            }
        }
        return KeychainKeyItems(
            stamp: { read(account) { $0 } },
            original: {
                let isAllowed = IsolatedKeychain[isOurs] != nil || IsolatedKeychain.ask()
                return isAllowed ? read(account) { SymmetricKey(data: $0) } : .failed(errSecUserCanceled)
            },
            addOriginal: { key in
                guard case .missing = read(account, { $0 }) else { return errSecDuplicateItem }
                (IsolatedKeychain[account], IsolatedKeychain[isOurs]) = (key.withUnsafeBytes { Data($0) }, Data())
                return errSecSuccess
            },
            // The value of the original is its stamp as well, and comes before the key here.
            own: { read(ownAccount) { ($0.count == 32 ? nil : SymmetricKey(data: $0.dropFirst(32)), $0.prefix(32)) } },
            ownMark: { read(ownAccount) { ($0.count > 32, $0.prefix(32)) } },
            saveOwn: { key, stamp in
                IsolatedKeychain[ownAccount] = stamp + (key?.withUnsafeBytes { Data($0) } ?? Data())
                return errSecSuccess
            },
            removeOriginal: { if IsolatedKeychain[isOurs] != nil { (IsolatedKeychain[account], IsolatedKeychain[isOurs]) = (nil, nil) } },
            removeOwn: { IsolatedKeychain[ownAccount] = nil }
        )
    }
}
#endif
