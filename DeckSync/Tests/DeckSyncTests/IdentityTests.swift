// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

@Suite(.timeLimit(.minutes(2)))
struct IdentityTests {
    private let schemes: [any SignatureScheme] = [MadeUpScheme(), MadeUpScheme(id: 0xFF02)]

    @Test func allSignaturesHaveToBeRight() throws {
        let identity = try DeviceIdentity(schemes)
        let statement = Data([1, 2, 3])
        let signatures = try identity.sign(statement, for: .host, schemes)
        #expect(identity.card.hasSigned(statement, with: signatures, for: .host, schemes))
        #expect(!identity.card.hasSigned(Data([1]), with: signatures, for: .host, schemes))
        #expect(!identity.card.hasSigned(statement, with: signatures, for: .caller, schemes), "a signature counts for the other role")
        #expect(!identity.card.hasSigned(statement, with: Array(signatures.dropLast()), for: .host, schemes))
        #expect(!identity.card.hasSigned(statement, with: [], for: .host, []))
        for index in signatures.indices {
            var changed = signatures
            changed[index][3] ^= 1
            #expect(!identity.card.hasSigned(statement, with: changed, for: .host, schemes), "signature \(index) does not matter")
        }
        let other = try DeviceIdentity(schemes)
        #expect(!other.card.hasSigned(statement, with: signatures, for: .host, schemes))
        // The same keys after a launch.
        #expect(try DeviceIdentity(stored: identity.stored()).card == identity.card)
    }

    @Test func newKeysAreSignedByTheOldOnes() throws {
        let first = try DeviceIdentity([schemes[0]])
        // A new suite needs one more key. The one that others know stays.
        let second = try first.succeeded(by: schemes, known: schemes, keeping: true)
        #expect(second.card.keys.first == first.card.keys.first && second.card.keys.count == 2)
        #expect(try second.succeeded(by: schemes, known: schemes, keeping: true).card == second.card)
        let third = try second.succeeded(by: schemes, known: schemes, keeping: false)
        #expect(Set(third.card.keys).isDisjoint(with: second.card.keys))

        let pin = IdentityFingerprint(of: first.card, with: .sha384)
        let way = try #require(third.successions(from: pin, [.sha384]))
        #expect(way.map(\.old) == [first.card, second.card] && way.last?.new == third.card)
        #expect(way.allSatisfy { $0.isValid(schemes) })
        let stranger = try DeviceIdentity(schemes)
        #expect(!IdentitySuccession(old: second.card, new: stranger.card, signatures: way[1].signatures).isValid(schemes))
        #expect(!IdentitySuccession(old: second.card, new: third.card, signatures: [way[1].signatures[0]]).isValid(schemes))
        #expect(third.successions(from: IdentityFingerprint(of: stranger.card, with: .sha384), [.sha384]) == nil)
        #expect(try DeviceIdentity(stored: third.stored()).successions == third.successions)
    }

    // MARK: Whole links

    private func pair(_ key: VaultKey, _ profile: CryptoProfile = .quick, _ secrets: (SecretBox, SecretBox) = (SecretBox(), SecretBox())) throws -> (Room, Device, Device) {
        let room = Room()
        return (
            room, try Device("mac", 1, in: room, ways: [.network], paired: key, profile: profile, secrets: secrets.0),
            try Device("phone", 2, in: room, model: .phone, ways: [.network], paired: key, profile: profile, secrets: secrets.1)
        )
    }

    private func meet(_ mac: Device, _ phone: Device) async throws {
        try await mac.link.start()
        try await phone.link.start()
        #expect(try await eventually(.seconds(30)) { await (mac.log.peers, phone.log.peers) == (["phone": .network], ["mac": .network]) })
    }

    /// The whole agreement happens once. After that a connection begins with some 200 bytes.
    @Test func devicesThatHaveMetResume() async throws {
        let key = VaultKey()
        let secrets = (SecretBox(), SecretBox())
        var sizes: [Int] = []
        for _ in 0..<3 {
            // Also after both apps were started again.
            let (room, mac, phone) = try pair(key, .real, secrets)
            try await meet(mac, phone)
            sizes.append(await room.written(.network))
            await mac.link.stop()
            await phone.link.stop()
        }
        #expect(sizes[0] > 150_000 && sizes[0] < 175_000)
        #expect(sizes[1] < 2500 && sizes[2] < 2500)
    }

    @Test func aDeviceWithOtherKeysIsRefused() async throws {
        let key = VaultKey()
        let secrets = (SecretBox(), SecretBox())
        var (_, mac, phone) = try pair(key, .quick, secrets)
        try await meet(mac, phone)
        await mac.link.stop()
        await phone.link.stop()

        // Somebody who has the shared secret says to be the phone.
        (_, mac, phone) = try pair(key, .quick, (secrets.0, SecretBox()))
        try await mac.copy(["a secret"])
        try await mac.link.start()
        try await phone.link.start()
        #expect(try await eventually { await mac.log.changed == ["phone"] })
        #expect(await mac.log.peers.isEmpty)
        #expect(try await phone.texts.isEmpty)
        // The person says that it is right.
        try await mac.link.forget("phone")
        #expect(try await eventually { try await phone.texts == ["a secret"] })
        await mac.link.stop()
        await phone.link.stop()
    }

    @Test func anUnknownPinDerivationIsRefusedUntilForgotten() async throws {
        let key = VaultKey()
        let secrets = (SecretBox(), SecretBox())
        var (_, mac, phone) = try pair(key, .quick, secrets)
        try await meet(mac, phone)
        await mac.link.stop()
        await phone.link.stop()

        // Replace the stored pin on the Mac with an unknown derivation id and clear session secrets so introduction runs.
        var entries = try KnownDevices(secrets.0, .quick).entries
        entries["phone"]?.identity = IdentityFingerprint(derivation: 0xFE, hash: Data(repeating: 0x42, count: 48))
        entries["phone"]?.secrets = []
        secrets.0.all["devices"] = try PropertyListEncoder.binary.encode(entries)

        (_, mac, phone) = try pair(key, .quick, secrets)
        try await mac.copy(["protected"])
        try await mac.link.start()
        try await phone.link.start()
        #expect(try await eventually { await mac.log.changed == ["phone"] })
        #expect(await mac.log.peers.isEmpty)
        #expect(try await phone.texts.isEmpty)

        // Only after explicit forget does the connection succeed.
        try await mac.link.forget("phone")
        #expect(try await eventually { try await phone.texts == ["protected"] })
        await mac.link.stop()
        await phone.link.stop()
    }

    @Test func aDeviceWithNewKeysIsFollowed() async throws {
        let key = VaultKey()
        let secrets = (SecretBox(), SecretBox())
        var (_, mac, phone) = try pair(key, .quick, secrets)
        try await meet(mac, phone)
        await mac.link.stop()
        // Twice, while the other one is away.
        try await phone.link.renewIdentity()
        try await phone.link.renewIdentity()
        await phone.link.stop()
        // And a newer Deck on both devices has another suite, so they do not resume.
        (_, mac, phone) = try pair(key, .test(SuitePolicy(offered: [.madeUp], accepted: [.quick])), secrets)
        try await meet(mac, phone)
        #expect(await (mac.log.changed, phone.log.changed) == ([], []))
        await mac.link.stop()
        await phone.link.stop()
    }

    /// The last agreement is older than a day.
    @Test func freshSecretsAreMixedIn() async throws {
        let key = VaultKey()
        let secrets = (SecretBox(), SecretBox())
        var (_, mac, phone) = try pair(key, .quick, secrets)
        try await meet(mac, phone)
        await mac.link.stop()
        await phone.link.stop()
        for store in [secrets.0, secrets.1] {
            var entries = try KnownDevices(store, .quick).entries
            for id in entries.keys { entries[id]?.agreed = Date(timeIntervalSinceNow: -NearbyLink.freshness - 10) }
            store.all["devices"] = try PropertyListEncoder.binary.encode(entries)
        }
        (_, mac, phone) = try pair(key, .quick, secrets)
        try await meet(mac, phone)
        func entries() throws -> [KnownDevices.Entry] { try [secrets.0, secrets.1].compactMap { try KnownDevices($0, .quick).entries.values.first } }
        #expect(try await eventually { try entries().allSatisfy { $0.agreed.timeIntervalSinceNow > -60 && $0.secrets.count == 1 } })
        let both = try entries()
        #expect(both.count == 2 && both[0].secrets == both[1].secrets)
        await mac.link.stop()
        await phone.link.stop()
        (_, mac, phone) = try pair(key, .quick, secrets)
        try await meet(mac, phone)
        await mac.link.stop()
        await phone.link.stop()
    }

    /// Both ways connect at once. The second must not need another whole agreement.
    @Test func twoWaysDoNotDisturbEachOther() async throws {
        let key = VaultKey()
        let secrets = (SecretBox(), SecretBox())
        var sizes: [Int] = []
        for _ in 0..<12 {
            let room = Room()
            let mac = try Device("mac", 1, in: room, paired: key, secrets: secrets.0)
            let phone = try Device("phone", 2, in: room, model: .phone, paired: key, secrets: secrets.1)
            try await meet(mac, phone)
            #expect(try await eventually { await mac.link.ways(to: "phone") == [.network, .bluetooth] })
            await mac.link.stop()
            await phone.link.stop()
            sizes.append(try KnownDevices(secrets.0, .quick).entries["phone"]?.secrets.count ?? 0)
        }
        #expect(sizes.allSatisfy { $0 > 0 && $0 <= 4 }, "\(sizes)")
    }
}
