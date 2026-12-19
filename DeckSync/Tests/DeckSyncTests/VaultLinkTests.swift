// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import Testing
import os

@testable import DeckSync

/// How the key of iCloud goes from device to device in the mode without iCloud Keychain.
@Suite(.timeLimit(.minutes(2)))
struct VaultLinkTests {
    private actor Taken {
        private(set) var keys: [VaultKey] = []
        private(set) var offers: [VaultOffer] = []
        func take(_ offer: VaultOffer) -> Bool {
            keys.append(offer.key)
            offers.append(offer)
            return true
        }
    }

    private let old = VaultKey(), new = VaultKey()

    private func vault(_ current: VaultKey, former: [VaultKey] = [], isHandedOn: Bool = false, guests: VaultGuests? = nil, _ taken: Taken) -> NearbyVault {
        let grant = guests.map { Vault.Grant(key: current.id, guests: $0) }
        return NearbyVault(current: current, former: former, isHandedOn: isHandedOn, grant: grant, take: { await taken.take($0) })
    }

    /// What CloudLink.setMode(.pairedOnly, for:) does with the link.
    private func change(_ device: Device, for others: Set<String>, _ taken: Taken) async {
        await device.link.setVault(vault(new, former: [old], isHandedOn: true, guests: await device.link.guests(among: others), taken))
    }

    private func meet(_ devices: Device...) async throws {
        for device in devices { try await device.link.start() }
        for device in devices { #expect(try await eventually { await device.log.peers.count == devices.count - 1 }) }
    }

    @Test func aKnownDeviceGetsTheNewKey() async throws {
        let room = Room()
        let (mac, phone) = (try Device("mac", 1, in: room, ways: [.network]), try Device("phone", 2, in: room, model: .phone, ways: [.network]))
        let (onMac, onPhone) = (Taken(), Taken())
        await mac.link.setVault(vault(old, onMac))
        await phone.link.setVault(vault(old, onPhone))
        try await meet(mac, phone)
        #expect(await onPhone.keys.isEmpty)

        // The person changes the mode on the Mac while the phone is connected.
        await change(mac, for: ["phone"], onMac)
        #expect(try await eventually { await onPhone.keys.contains(new) })
        await phone.link.setVault(vault(new, former: [old], isHandedOn: true, onPhone))
        try await mac.copy(["after the change"])
        #expect(try await eventually { try await phone.texts == ["after the change"] })

        // A phone that was away knows only the old key.
        await phone.link.stop()
        await phone.link.setVault(vault(old, onPhone))
        let before = await onPhone.keys.count
        try await phone.link.start()
        #expect(try await eventually { await onPhone.keys.count > before })
        #expect(await onPhone.keys.allSatisfy { $0 == new })
        await mac.link.stop()
        await phone.link.stop()
    }

    @Test func aChangeWhileConnectingUsesTheNewGuestList() async throws {
        let mac = try Device("mac", 1, in: Room())
        let tablet = try Device("tablet", 2, in: Room(), model: .tablet)
        let onMac = Taken()
        await mac.link.setVault(vault(old, onMac))
        await tablet.link.setVault(vault(old, Taken()))
        try await mac.link.start()
        try await tablet.link.start()
        let changed = vault(new, former: [old], isHandedOn: true, guests: VaultGuests(), onMac)
        let (a, b) = Pipe.pair()
        let progress = OSAllocatedUnfairLock(initialState: (changed: false, ended: false))
        let host = Task {
            defer { progress.withLock { $0.ended = true } }
            return await mac.link.serve(a, as: nil) { _ in
                await mac.link.setVault(changed)
                progress.withLock { $0.changed = true }
            }
        }
        async let caller = tablet.link.serve(b, as: .caller(old))
        #expect(try await eventually { progress.withLock { $0.changed } })
        #expect(try await eventually(.seconds(2)) { progress.withLock { $0.ended } })
        #expect(await mac.link.peers.isEmpty)
        await tablet.link.stop()
        await mac.link.stop()
        #expect(await host.value == "tablet")
        _ = await caller
    }

    /// The person does not choose the tablet, or does not even see it, because it never wrote who it is. It is
    /// connected at the change, is forgotten and met anew, comes back
    /// later, and tries another device that has the key.
    @Test func aDeviceThatWasLeftOutDoesNotGetTheKey() async throws {
        let room = Room()
        let (mac, other, tablet) = (try Device("mac", 1, in: room), try Device("other", 2, in: room), try Device("tablet", 3, in: room, model: .tablet))
        let (onMac, onOther, onTablet) = (Taken(), Taken(), Taken())
        for (device, taken) in [(mac, onMac), (other, onOther), (tablet, onTablet)] { await device.link.setVault(vault(old, taken)) }
        try await meet(mac, other, tablet)

        await change(mac, for: ["other"], onMac)
        #expect(try await eventually { await onOther.keys.contains(new) })
        await other.link.setVault(vault(new, former: [old], isHandedOn: true, onOther))
        // The connections that were there end too.
        #expect(try await eventually { await (mac.log.peers["tablet"], other.log.peers["tablet"]) == (nil, nil) })

        // With the key come those before it, for the proofs.
        let given = try #require(await onOther.offers.first)
        #expect(given.former == [old] && given.under == old.id && !given.isFromCode)

        // To forget it does not help it. Each of the two refuses it alone as well.
        try await mac.link.forget("tablet")
        for away in [mac, other] {
            let here = away === mac ? other : mac
            await away.link.stop()
            await tablet.link.stop()
            try await tablet.link.start()
            try await here.copy(["only for guests"])
            try await Task.sleep(for: .milliseconds(400))
            #expect(await here.log.peers["tablet"] == nil)
            try await away.link.start()
            #expect(try await eventually { await (mac.log.peers["other"], other.log.peers["mac"]) != (nil, nil) })
        }
        #expect(await onTablet.keys.isEmpty)
        #expect(try await !tablet.texts.contains("only for guests"))

        // With a code it gets everything.
        _ = try await tablet.link.join(other.link.makeOffer())
        #expect(try await eventually { await onTablet.keys.contains(new) })
        #expect(await onTablet.offers.last?.isFromCode == true)
        for device in [mac, other, tablet] { await device.link.stop() }
    }

    /// Only a device that this one has met gets the new key without a code, and none without the link for nearby
    /// devices. CloudLink.keyGuests says so before the person changes the mode.
    @Test func aDeviceThatWasNeverMetIsNoGuest() async throws {
        let room = Room()
        let (mac, phone) = (try Device("mac", 1, in: room, ways: [.network]), try Device("phone", 2, in: room, model: .phone, ways: [.network]))
        let (onMac, onPhone) = (Taken(), Taken())
        await mac.link.setVault(vault(old, onMac))
        await phone.link.setVault(vault(old, onPhone))
        #expect(await CloudLink.keyGuests(of: phone.link, among: ["mac", "tablet"]).isEmpty)
        try await meet(mac, phone)
        #expect(await CloudLink.keyGuests(of: phone.link, among: ["mac", "tablet"]) == ["mac"])
        #expect(await CloudLink.keyGuests(of: phone.link, among: ["tablet"]).isEmpty)
        #expect(await CloudLink.keyGuests(of: nil, among: ["mac", "tablet"]).isEmpty)
        await mac.link.stop()
        await phone.link.stop()
    }

    /// The two are connected because they were paired. That is no reason to give the key of iCloud away.
    @Test func aPairedDeviceThatWasNotChosenStaysWithoutTheKey() async throws {
        let (room, paired) = (Room(), VaultKey())
        let (mac, phone) = (try Device("mac", 1, in: room, paired: paired), try Device("phone", 2, in: room, model: .phone, paired: paired))
        let (onMac, onPhone) = (Taken(), Taken())
        await mac.link.setVault(vault(old, onMac))
        await phone.link.setVault(vault(old, onPhone))
        try await meet(mac, phone)
        await change(mac, for: [], onMac)
        try await mac.copy(["paired devices still sync"])
        #expect(try await eventually { try await phone.texts == ["paired devices still sync"] })
        #expect(await onPhone.keys.isEmpty)
        await mac.link.stop()
        await phone.link.stop()
    }

    /// The list says with which keys a device is a guest. One that only has its name is not.
    @Test func aGuestIsRecognizedByItsKeys() throws {
        var known = try KnownDevices(SecretBox(), .quick)
        let (real, other) = (IdentityFingerprint(derivation: 1, hash: Data([1])), IdentityFingerprint(derivation: 1, hash: Data([2])))
        let suite = try #require(CryptoProfile.quick[.quick])
        let secret = ChainSecret(root: SymmetricKey(size: .bits256), transcript: Data(), suite: suite, generation: 1)
        try known.meet("phone", other, secret, key: old.id, at: Date())
        try known.allow(VaultGuests(devices: ["phone": real, "tablet": real]), new.id)
        #expect(!known.mayHave("phone", new.id) && known.mayHave("tablet", new.id) && !known.mayHave("tablet", old.id))
        #expect(known["phone"]?.identity == other && known["tablet"]?.identity == real)
    }

    /// The phone and the other Mac have never met. The list says who the phone is.
    @Test func aGuestGetsTheKeyFromADeviceThatItHasNeverMet() async throws {
        let (first, second) = (Room(), Room())
        let (macBox, phoneBox, otherBox) = (SecretBox(), SecretBox(), SecretBox())
        let (onMac, onOther, onPhone) = (Taken(), Taken(), Taken())
        for (name, number, model, box, taken) in [("phone", 2, DeviceProfile.Model.phone, phoneBox, onPhone), ("other", 3, .mac, otherBox, onOther)] {
            let mac = try Device("mac", 1, in: first, secrets: macBox)
            let device = try Device(name, UInt64(number), in: first, model: model, secrets: box)
            await mac.link.setVault(vault(old, onMac))
            await device.link.setVault(vault(old, taken))
            try await meet(mac, device)
            await mac.link.stop()
            await device.link.stop()
        }
        // The change, with only the other Mac nearby.
        let (mac, other) = (try Device("mac", 1, in: first, secrets: macBox), try Device("other", 3, in: first, secrets: otherBox))
        await mac.link.setVault(vault(old, onMac))
        await other.link.setVault(vault(old, onOther))
        try await meet(mac, other)
        await change(mac, for: ["phone", "other"], onMac)
        #expect(try await eventually { await onOther.keys.contains(new) })
        await mac.link.stop()
        await other.link.stop()

        // Somebody who only has the old key and says to be the phone is not it.
        let (keeper, thief) = (try Device("other", 3, in: second, secrets: otherBox), try Device("phone", 4, in: second, model: .phone))
        let onThief = Taken()
        await keeper.link.setVault(vault(new, former: [old], isHandedOn: true, onOther))
        await thief.link.setVault(vault(old, onThief))
        try await keeper.link.start()
        try await thief.link.start()
        try await Task.sleep(for: .milliseconds(400))
        #expect(await keeper.log.peers.isEmpty)
        #expect(await onThief.keys.isEmpty)
        await thief.link.stop()

        let phone = try Device("phone", 2, in: second, model: .phone, secrets: phoneBox)
        await phone.link.setVault(vault(old, onPhone))
        try await phone.link.start()
        #expect(try await eventually { await onPhone.keys.contains(new) })
        await keeper.link.stop()
        await phone.link.stop()
    }

    /// The old key was in iCloud Keychain. Whoever took it from there gets neither the new one nor a clip.
    @Test func theOldKeyAloneOpensNothing() async throws {
        let room = Room()
        let (mac, thief) = (try Device("mac", 1, in: room), try Device("thief", 2, in: room))
        let (onMac, onThief) = (Taken(), Taken())
        await mac.link.setVault(vault(new, former: [old], isHandedOn: true, onMac))
        await thief.link.setVault(vault(old, onThief))
        try await mac.copy(["a secret"])
        try await mac.link.start()
        try await thief.link.start()
        try await Task.sleep(for: .milliseconds(400))
        #expect(await (mac.log.peers, thief.log.peers) == ([:], [:]))
        #expect(await onThief.keys.isEmpty)
        #expect(try await thief.texts.isEmpty)
        await mac.link.stop()
        await thief.link.stop()
    }

    /// Another person has signed in, nobody has, or the data was deleted.
    @Test func theKeyOfAnotherAccountIsNotUsed() async throws {
        for status in [CloudStatus.off, .problem(.noAccount), .problem(.accountChanged), .problem(.dataDeleted)] { #expect(!status.allowsKey) }
        for status in [
            CloudStatus.starting, .upToDate(Date()), .sending(1), .resealing(1), .problem(.offline), .problem(.needsPairing), .problem(.waitingForKey),
            .problem(.storageFull), .problem(.waitingForRoom), .problem(.restricted), .problem(.unavailable),
        ] { #expect(status.allowsKey) }

        // What CloudLink does then: the connection ends at once, and the other device is not found again.
        let room = Room()
        let (mac, phone) = (try Device("mac", 1, in: room), try Device("phone", 2, in: room, model: .phone))
        let taken = Taken()
        for device in [mac, phone] { await device.link.setVault(vault(old, former: [new], taken)) }
        try await meet(mac, phone)
        await mac.link.setVault(NearbyVault())
        #expect(try await eventually { await (mac.log.peers, phone.log.peers) == ([:], [:]) })
        try await mac.copy(["of somebody else"])
        try await Task.sleep(for: .milliseconds(300))
        #expect(await mac.log.peers.isEmpty)
        #expect(try await phone.texts.isEmpty)
        await mac.link.stop()
        await phone.link.stop()
    }

    @Test func withICloudKeychainNoKeyIsHandedOn() async throws {
        let room = Room()
        let (mac, phone) = (try Device("mac", 1, in: room), try Device("phone", 2, in: room, model: .phone))
        let taken = Taken()
        await mac.link.setVault(vault(old, taken))
        await phone.link.setVault(vault(old, taken))
        try await meet(mac, phone)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await taken.keys.isEmpty)
        await mac.link.stop()
        await phone.link.stop()
    }

    /// The other device may belong to another account. It syncs, and the key of iCloud is none of its business.
    @Test func withICloudKeychainAlsoADeviceThatJoinsGetsNoKey() async throws {
        let room = Room()
        let (mac, phone) = (try Device("mac", 1, in: room), try Device("phone", 2, in: room, model: .phone))
        let (onMac, onPhone) = (Taken(), Taken())
        await mac.link.setVault(vault(old, onMac))
        await phone.link.setVault(NearbyVault(take: { await onPhone.take($0) }))
        try await mac.link.start()
        try await phone.link.start()
        _ = try await phone.link.join(mac.link.makeOffer())
        try await mac.copy(["for both"])
        #expect(try await eventually { try await phone.texts == ["for both"] })
        #expect(await onPhone.keys.isEmpty)
        await mac.link.stop()
        await phone.link.stop()
    }

    /// A device that joins with a code gets the key of iCloud over its first connection.
    @Test func aDeviceThatJoinsGetsTheKeyOfICloud() async throws {
        let room = Room()
        let (mac, phone) = (try Device("mac", 1, in: room), try Device("phone", 2, in: room, model: .phone))
        let (onMac, onPhone) = (Taken(), Taken())
        await mac.link.setVault(vault(new, isHandedOn: true, onMac))
        await phone.link.setVault(NearbyVault(take: { await onPhone.take($0) }))
        try await mac.link.start()
        try await phone.link.start()
        _ = try await phone.link.join(mac.link.makeOffer())
        #expect(try await eventually { await onPhone.keys.first == new })
        await mac.link.stop()
        await phone.link.stop()
    }
}
