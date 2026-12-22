// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Brings all devices of a person to one key, and replaces it when the person wants the other mode. The
/// steps are those of Spec/Vault.tla and Spec/Switch.tla. The app can end between any two of them.
actor Vault {
    enum Standing: Sendable, Equatable {
        case open(VaultKey)
        /// Another device made the key, and the keychain has not brought it yet.
        case waiting(VaultKey.ID)
        /// The key comes only from another device directly.
        case needsPairing(VaultKey.ID)
        /// The record in iCloud does not follow from the one that this device knows. Somebody else may have
        /// written it. The device keeps its key and writes nothing.
        case changed
    }

    /// What a claim in iCloud is for this device.
    private enum Verdict {
        /// It follows from the one that this device knows.
        case proven(VaultClaim)
        /// A key is missing that one of its proofs needs.
        case open(found: VaultClaim, missing: VaultKey.ID)
        case refused
    }

    /// What the person has asked for and is not done.
    private struct Wish: Codable {
        let mode: VaultMode
        let key: VaultKey.ID
        var guests = VaultGuests()
    }

    /// Who may have a key from this device.
    struct Grant: Sendable, Equatable, Codable {
        let key: VaultKey.ID
        let guests: VaultGuests
    }

    private enum StateKey {
        static let claim = "vault.claim"
        static let since = "vault.since"
        static let wish = "vault.wish"
        static let grant = "vault.grant"
        static func read(_ id: VaultKey.ID) -> String { "vault.read.\(id)" }
    }

    /// How long a device may write without a new look at the claim.
    static let checkInterval: TimeInterval = 10 * 60
    /// After so long nobody writes into the zones of an older key any more.
    static let silence: TimeInterval = 60 * 60

    private let keys: VaultKeyring
    private let claim: any KeyClaim
    private let zones: any VaultZones
    private let replica: Replica
    /// The last key that another device gave. It is stored when it turns out to be the one that counts.
    private var offered: VaultOffer?
    private var turn: Task<Void, Never>?

    init(keys: VaultKeyring, claim: any KeyClaim, zones: any VaultZones, replica: Replica) {
        self.keys = keys
        self.claim = claim
        self.zones = zones
        self.replica = replica
    }

    // MARK: The claim

    /// The claim as it was at the last look, also without a connection.
    func known() async throws -> VaultClaim? { try await stored(StateKey.claim) }

    private func stored<T: Decodable>(_ name: String) async throws -> T? {
        try await replica.state(name).flatMap { try? PropertyListDecoder().decode([T].self, from: $0).first }
    }

    private func store<T: Encodable>(_ name: String, _ value: T?) async throws {
        // A property list does not begin with a single value.
        try await replica.setState(name, value.map { try PropertyListEncoder.binary.encode([$0]) })
    }

    /// Another account signed in. What is known is about the one before.
    func forget() async throws {
        for name in [StateKey.claim, StateKey.since, StateKey.wish, StateKey.grant] { try await replica.setState(name, nil) }
    }

    /// What reads the claim and writes it goes one after another. Otherwise an older answer could replace a
    /// newer one that this device follows already.
    private func inTurn<T: Sendable>(_ work: @escaping @Sendable (isolated Vault) async throws -> T) async throws -> T {
        let before = turn
        let task = Task {
            await before?.value
            return try await work(self)
        }
        turn = Task { _ = try? await task.value }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Asks iCloud which key counts, and does what the person has asked for.
    ///
    /// - Parameter isAskedFor: The person turned sync on just now. After `changed` it goes on then. In the mode
    ///   `pairedOnly` the claim of this device is written again, and in the other one the claim in iCloud is
    ///   taken: there this device has to rely on iCloud Keychain anyway.
    func check(now: Date = Date(), isAskedFor: Bool = false) async throws -> Standing {
        try await inTurn { try await $0.look(now, isAskedFor) }
    }

    private func look(_ now: Date, _ isAskedFor: Bool) async throws -> Standing {
        var verdict = Verdict.refused
        var found: VaultClaim?
        do {
            found = try await claim.current()
            if found == nil {
                guard let mine = try await own(isAskedFor) else { return try await standing() }
                found = try await claim.create(mine)
            }
            if let found { verdict = try await judge(found, now) }
        } catch SealError.malformed {}
        if case .refused = verdict, isAskedFor {
            if try await known()?.mode != .pairedOnly, let found, found.isSound, try anyKey(found.key, now).map({ found.isSealed(by: $0) }) ?? true {
                verdict = .proven(found)
            } else if let mine = try await own(isAskedFor) {
                verdict = .proven(try await claim.restore(mine))
            }
        }
        switch verdict {
        case .proven(let claim):
            guard let result = try await carryOut(claim, now) else { return .changed }
            try await follow(result, now)
            return try await standing()
        case .open(let found, let missing):
            if found.mode == .pairedOnly { return .needsPairing(found.key) }
            return found.key == missing ? .waiting(found.key) : .changed
        case .refused: return .changed
        }
    }

    private func follow(_ claim: VaultClaim, _ now: Date) async throws {
        if let offered, offered.key.id == claim.key {
            if try keys.key(claim.key) == nil { try keys.keep(offered.key) }
            self.offered = nil
        }
        // A copy of its own: another device clears the old key out of iCloud Keychain, and this one may not have
        // followed yet. It needs the key for the proofs, and to be recognized nearby.
        if let key = try keys.key(claim.key) { try keys.keep(key) }
        if try await known()?.key != claim.key { try await store(StateKey.since, now) }
        try await store(StateKey.claim, claim)
        let wish: Wish? = try await stored(StateKey.wish)
        if try keys.key(claim.key) != nil { try keys.leaveBehind(except: Set([claim.key] + claim.old + (wish.map { [$0.key] } ?? [])), now: now) }
    }

    private func standing() async throws -> Standing {
        guard let claim = try await known() else { return .changed }
        if let key = try keys.key(claim.key) { return .open(key) }
        return claim.mode == .automatic ? .waiting(claim.key) : .needsPairing(claim.key)
    }

    /// For a cloud that nobody uses yet, or not any more. Everything stays as it was before, if it was. A
    /// device that waits for its key makes no other one.
    private func own(_ isAskedFor: Bool) async throws -> VaultClaim? {
        if let before = try await known() {
            if let key = try keys.key(before.key) { return before.renewed(old: before.old, by: key) }
            guard isAskedFor, before.mode == .automatic else { return nil }
        }
        // Left over from a run that ended before the claim.
        let key = try keys.sharedKeys().min { $0.id < $1.id } ?? VaultKey()
        try keys.share(key)
        return VaultClaim(.init(key: key.id, mode: .automatic), number: 1, sealedBy: key)
    }

    // MARK: Proofs

    /// Also the keys that do not count any more, and those that another device has just given.
    private func anyKey(_ id: VaultKey.ID, _ now: Date) throws -> VaultKey? {
        try keys.key(id) ?? keys.formerKeys(now: now).first { $0.id == id } ?? offered.flatMap { offer in ([offer.key] + offer.former).first { $0.id == id } }
    }

    /// Whether the claim follows from the one that this device knows, over a proof for every step between
    /// them. A device that knows nothing yet takes what it finds.
    private func judge(_ found: VaultClaim, _ now: Date) async throws -> Verdict {
        guard found.isSound else { return .refused }
        let key = try anyKey(found.key, now)
        guard key.map({ found.isSealed(by: $0) }) ?? true else { return .refused }
        guard let known = try await known() else { return .proven(found) }
        if try isBelieved(found, known) { return .proven(found) }
        guard found.number >= known.number else { return .refused }
        var reached = known
        for step in found.steps where step.number > known.number {
            guard step.from == reached.place, step.number > reached.number else { return .refused }
            guard let before = try anyKey(step.from.key, now) else {
                // What is proven so far counts. An easier claim cannot replace it any more.
                if reached != known { try await follow(reached, now) }
                return .open(found: found, missing: step.from.key)
            }
            guard step.isProven(by: before) else { return .refused }
            reached = VaultClaim(step.to, number: step.number, steps: found.steps, sealedBy: nil)
        }
        guard reached.place == found.place else { return .refused }
        // Without the key there is no telling whether the rest of the record is right.
        return .proven(key == nil ? reached : found)
    }

    /// Another device gave the key of this claim directly. A device that follows a paired key believes it over
    /// a connection under that key: a device uses for connections only keys that it has followed, and then
    /// the same rules have kept it from being led astray. To know the other device is not enough.
    private func isBelieved(_ found: VaultClaim, _ known: VaultClaim) throws -> Bool {
        guard let offered, offered.key.id == found.key, found.isSealed(by: offered.key) else { return false }
        if offered.isFromCode { return true }
        return try known.mode == .pairedOnly && offered.under == known.key && keys.key(known.key) != nil
    }

    /// Another device has given its key to this one. The next look at the claim says what it is worth.
    /// Returns false when there is nothing new about it.
    func take(_ offer: VaultOffer) async throws -> Bool {
        if try await known()?.key == offer.key.id, try keys.key(offer.key.id) != nil { return false }
        offered = offer
        return true
    }

    // MARK: Changing the mode

    /// What the person wants and does not count yet.
    func wish() async throws -> VaultMode? { (try await stored(StateKey.wish) as Wish?)?.mode }

    /// What the person wants. It is stored with the new key, which is on this device before it counts.
    ///
    /// Throws without a connection, and then nothing has changed. A key that was put into iCloud Keychain
    /// cannot be taken back, so from here on the wish stays until it is fulfilled.
    ///
    /// - Parameter guests: Who may get the new key from this device. Who is met later is not among them.
    func ask(for mode: VaultMode, guests: VaultGuests = VaultGuests()) async throws {
        _ = try await claim.current()
        try await inTurn { try await $0.wish(for: mode, guests) }
    }

    private func wish(for mode: VaultMode, _ guests: VaultGuests) async throws {
        guard let current = try await known(), current.mode != mode, let key = try keys.key(current.key) else { return }
        switch mode {
        case .pairedOnly:
            // The old key was in iCloud Keychain.
            let new = VaultKey()
            try keys.keep(new)
            try await store(StateKey.wish, Wish(mode: mode, key: new.id, guests: guests))
        case .automatic:
            try await store(StateKey.wish, Wish(mode: mode, key: key.id))
            try keys.keep(key)
            try keys.share(key)
        }
    }

    /// Returns the claim that counts afterwards, or nil when it does not follow from the one that this device
    /// knows.
    private func carryOut(_ proven: VaultClaim, _ now: Date) async throws -> VaultClaim? {
        guard let wish: Wish = try await stored(StateKey.wish) else { return proven }
        var current = proven
        for _ in 0..<5 {
            // Somebody else was faster with the same wish, or the key does not count any more.
            guard current.mode != wish.mode, wish.mode == .pairedOnly || wish.key == current.key else {
                if wish.mode == .pairedOnly, wish.key != current.key { try keys.drop(wish.key) }
                try await store(StateKey.wish, Wish?.none)
                return current
            }
            guard let before = try keys.key(current.key), let key = try keys.key(wish.key) else { return current }
            if wish.mode == .automatic { try keys.share(key) }
            // Stored before the claim: the app may end when the key counts and before anybody has it.
            if wish.mode == .pairedOnly { try await store(StateKey.grant, Grant(key: wish.key, guests: wish.guests)) }
            if let new = try await claim.replace(current, with: current.followed(by: key, wish.mode, before: before)) {
                try await store(StateKey.wish, Wish?.none)
                return new
            }
            guard let latest = try await claim.current() else { throw CryptoError.unavailable }
            guard case .proven(let next) = try await judge(latest, now) else { return nil }
            current = next
        }
        return current
    }

    /// For `NearbyLink`, which remembers it with what it knows of the devices. After that this copy goes, so
    /// that a device that the person removes later stays out.
    func grant() async throws -> Grant? { try await stored(StateKey.grant) }
    func forgetGrant() async throws { try await store(StateKey.grant, Grant?.none) }

    // MARK: Old keys

    func formerKeys(now: Date = Date()) throws -> [VaultKey] { try keys.formerKeys(now: now) }

    /// Those that still have zones and that this device has.
    func oldKeys() async throws -> [VaultKey] { try await known()?.old.compactMap { try keys.key($0) } ?? [] }

    /// Brings over what is in the zones of older keys, and clears them away when everything is in the new
    /// ones and nobody writes into them any more. Returns whether nothing is left to do for this device.
    func tidy(now: Date = Date()) async throws -> Bool {
        guard let before = try await known(), !before.old.isEmpty else { return true }
        // Since this device knows of the key that counts now, by its own clock at both ends.
        let since: Date = try await stored(StateKey.since) ?? now
        for key in try await oldKeys() {
            _ = try await read(key)
            if now.timeIntervalSince(since) > Self.silence { try await inTurn { try await $0.clearAway(key, before.key, now) } }
        }
        return try await oldKeys().isEmpty
    }

    private func clearAway(_ key: VaultKey, _ counting: VaultKey.ID, _ now: Date) async throws {
        guard let found = try await claim.current(), case .proven(let current) = try await judge(found, now), current.key == counting,
            current.old.contains(key.id), let own = try keys.key(counting)
        else { return }
        // For the last time.
        guard try await read(key), try await isAllSaved() else { return }
        try await zones.delete(key.id)
        guard let new = try await claim.replace(current, with: current.renewed(old: current.old.filter { $0 != key.id }, by: own)) else { return }
        try await store(StateKey.claim, new)
        try await replica.setState(StateKey.read(key.id), nil)
        try keys.keep(key)
        try keys.leaveBehind(except: Set([new.key] + new.old), now: now)
        try keys.unshare(key.id)
    }

    /// Returns false when there is something that this device cannot read now. When only a newer Deck can
    /// read it, one has to do this. A record that did not come is read again the next time.
    private func read(_ key: VaultKey) async throws -> Bool {
        while true {
            let token = try await replica.state(StateKey.read(key.id))
            guard let page = try await zones.documents(of: key, since: token) else { return true }
            let result = try await replica.receive(page.documents, upTo: nil)
            if page.unreadable > 0 || !result.rejected.isEmpty { return false }
            try await replica.setState(StateKey.read(key.id), page.token)
            if page.isLast { return true }
        }
    }

    private func isAllSaved() async throws -> Bool {
        guard try await replica.unsentNames(.later, limit: 1).isEmpty else { return false }
        return try await replica.blobTasks(limit: 1).isEmpty
    }
}
