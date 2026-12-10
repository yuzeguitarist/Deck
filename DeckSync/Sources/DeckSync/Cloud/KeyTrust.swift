// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// How far `CloudLink` trusts the key with which it runs.
///
/// The key of the last run reads what is in iCloud at once, also without a connection. Before anything is sent with
/// it, the link looks whether the account and the key are still those that this device knows: another account may
/// have signed in since, or another device may have replaced the key. Clips wait for a look a short while ago, and
/// messages for one in this run. Whatever may have changed takes the key from messages at once.
struct KeyTrust {
    /// A look at the account and the claim, as things were when it began.
    struct Look { fileprivate let changes: Int }

    /// For reading, and for what waits for a look.
    private(set) var sealer: Sealer?
    private var checked: ContinuousClock.Instant?
    /// How often something may have changed. A look that began before the last time counts for nothing.
    private var changes = 0

    /// A run begins with this key.
    ///
    /// - Parameter isChecked: The account and the claim were looked at just now.
    mutating func run(with sealer: Sealer, isChecked: Bool, at now: ContinuousClock.Instant = .now) {
        changes += 1
        self.sealer = sealer
        checked = isChecked ? now : nil
    }

    func look() -> Look { Look(changes: changes) }

    /// The look found the account and the key that this device knows. Returns whether that counts.
    mutating func found(_ look: Look, at now: ContinuousClock.Instant = .now) -> Bool {
        guard look.changes == changes, sealer != nil else { return false }
        checked = now
        return true
    }

    /// The account or the key may have changed.
    mutating func doubt() {
        changes += 1
        checked = nil
    }

    /// No key may be used.
    mutating func drop() {
        doubt()
        sealer = nil
    }

    /// Whether clips may be sent.
    func isVerified(at now: ContinuousClock.Instant = .now) -> Bool {
        checked.map { $0.duration(to: now) < .seconds(Vault.checkInterval) } ?? false
    }

    /// The key for messages.
    var forMessages: Sealer? { checked == nil ? nil : sealer }
}
