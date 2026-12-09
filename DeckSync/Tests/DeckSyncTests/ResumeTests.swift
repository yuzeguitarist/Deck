// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import Testing

@testable import DeckSync

/// Takes the steps of Spec/Resume.tla in random order on the real code: two connections at once, apps
/// that end at any point, fresh secrets, and a device that is restored from a backup.
struct ResumeTests {
    private struct Line {
        var caller: [NearbyHandshake.Known]?
        var used: ChainSecret?
        var isOn: Set<Int> = []
        /// Marks on their way to each device, and fresh secrets on their way to the caller.
        var wires: [[(mark: Data?, fresh: ChainSecret?)]] = [[], []]
    }

    private final class World {
        let suite = Suite.quick
        let key = VaultKey()
        let stores = [SecretBox(), SecretBox()]
        var devices: [KnownDevices]
        var lines = [Line(), Line()]
        /// Secrets of connections that a device has heard the end of.
        var over: [[ChainSecret]] = [[], []]
        var agreements = 0
        /// One of the devices was set back. Until they agree anew they may have nothing in common.
        var isRestored = false
        var restores = 0

        init() throws {
            devices = try stores.map { try KnownDevices($0, .quick) }
            try agree()
        }

        func name(_ device: Int) -> String { device == 0 ? "host" : "caller" }

        func agree() throws {
            agreements += 1
            let generation = max(devices[0].nextGeneration(with: "host"), devices[1].nextGeneration(with: "caller"))
            let secret = ChainSecret(root: SymmetricKey(size: .bits256), transcript: Data(), suite: suite, generation: generation)
            for device in 0...1 {
                try devices[device].meet(name(device), IdentityFingerprint(derivation: 1, hash: Data()), secret, key: key.id, at: Date())
            }
            isRestored = false
        }

        func secrets(_ device: Int) -> [ChainSecret] { devices[device].entries.values.first?.secrets ?? [] }

        func call(_ line: Int) {
            guard lines[line].used == nil, lines[line].caller == nil else { return }
            lines[line].caller = devices[0].secrets
        }

        func answer(_ line: Int) throws {
            guard let known = lines[line].caller else { return }
            lines[line].caller = nil
            let call = try NearbyHandshake.Caller(key: key, profile: .quick, known: known)
            let host = try NearbyHandshake.Host(call.call, keys: [key], profile: .quick, known: devices[1].secrets)
            if case .opened(let opened) = try call.take(host.answer) {
                #expect(opened.resumed?.secret == host.opened?.resumed?.secret)
                lines[line].used = opened.resumed?.secret
            } else {
                #expect(isRestored || known != devices[0].secrets, "two devices that met have nothing in common")
                try agree()
            }
        }

        func advance(_ line: Int, _ device: Int) throws {
            guard let used = lines[line].used, lines[line].isOn.insert(device).inserted else { return }
            if let mark = try devices[device].advance(name(device), after: used, key: key.id) { lines[line].wires[1 - device].append((mark, nil)) }
        }

        func receive(_ line: Int, _ device: Int) throws {
            guard !lines[line].wires[device].isEmpty, let used = lines[line].used else { return }
            let (mark, fresh) = lines[line].wires[device].removeFirst()
            if let fresh {
                if let mark = try devices[device].mix(name(device), fresh, isConfirmed: true, at: Date()) { lines[line].wires[1 - device].append((mark, nil)) }
            } else if let mark {
                let isKnown = secrets(device).contains { $0.mark(suite) == mark }
                try devices[device].confirm(name(device), mark)
                if isKnown, mark == used.next(suite).mark(suite) { over[device].append(used) }
            }
        }

        func refresh(_ line: Int) throws {
            guard let used = lines[line].used, lines[line].isOn.count == 2, secrets(1).contains(used.next(suite)) else { return }
            let fresh = used.next(suite).mixed(with: [SymmetricKey(size: .bits256)], transcript: Data(), suite)
            if try devices[1].mix("caller", fresh, isConfirmed: false, at: Date()) != nil { lines[line].wires[0].append((nil, fresh)) }
        }

        func restart(_ device: Int) throws {
            lines = [Line(), Line()]
            devices[device] = try KnownDevices(stores[device], .quick)
        }

        func expectTheRules(_ context: String) {
            if !isRestored { #expect(!Set(secrets(0)).isDisjoint(with: secrets(1)), "\(context): nothing in common") }
            for device in 0...1 where restores == 0 {
                for past in over[device] {
                    // Neither the secret of a connection that is over nor one that it comes from.
                    #expect(!secrets(device).contains { $0 == past || $0.leads(to: past, suite) }, "\(context): the past is open")
                }
                #expect(secrets(device).count <= 6, "\(context): \(secrets(device).count) secrets")
            }
        }
    }

    @Test(arguments: [false, true]) func twoDevicesAlwaysHaveASecretInCommon(restores: Bool) throws {
        for seed in 0..<400 {
            var dice = Dice(seed)
            let world = try World()
            var copies = world.stores.map(\.all)
            for step in 1...150 {
                let (line, device) = (dice.roll(2), dice.roll(2))
                switch dice.roll(30) {
                case 0...4: world.call(line)
                case 5...9: try world.answer(line)
                case 10...15: try world.advance(line, device)
                case 16...23: try world.receive(line, device)
                case 24: try world.refresh(line)
                case 25...26: world.lines[line] = Line()
                case 27: try world.restart(device)
                case 28 where restores: copies[device] = world.stores[device].all
                case 29 where restores:
                    world.stores[device].all = copies[device]
                    world.isRestored = true
                    world.restores += 1
                    try world.restart(device)
                default: break
                }
                world.expectTheRules("seed \(seed), step \(step)")
            }
            if !restores { #expect(world.agreements <= 3, "seed \(seed): \(world.agreements) whole agreements") }

            // When nothing disturbs them, one secret is left.
            world.lines = [Line(), Line()]
            for _ in 0..<2 {
                world.call(0)
                try world.answer(0)
                for device in 0...1 { try world.advance(0, device) }
                for device in 0...1 { while !world.lines[0].wires[device].isEmpty { try world.receive(0, device) } }
                world.lines[0] = Line()
            }
            #expect(world.secrets(0).count == 1 && world.secrets(0) == world.secrets(1), "seed \(seed)")
        }
    }

    /// A slow connection began with a secret that two others have left behind.
    @Test func aSlowConnectionBringsNothingBack() throws {
        let world = try World()
        world.call(1)
        try world.answer(1)
        for _ in 0..<2 {
            world.call(0)
            try world.answer(0)
            for device in 0...1 { try world.advance(0, device) }
            for device in 0...1 { try world.receive(0, device) }
            world.lines[0] = Line()
        }
        let before = world.secrets(0)
        #expect(before.count == 1)
        for device in 0...1 { try world.advance(1, device) }
        #expect(world.secrets(0) == before && world.secrets(1) == before)
        world.expectTheRules("after the slow one")
    }

    @Test func aSuiteThatIsOutOfUseIsNotResumed() throws {
        let store = SecretBox()
        let before = CryptoProfile.test(SuitePolicy(offered: [.madeUp], accepted: [.quick]))
        var devices = try KnownDevices(store, before)
        let identity = IdentityFingerprint(derivation: 1, hash: Data([1]))
        for (name, suite) in [("old", Suite.quick), ("new", .madeUp)] {
            let secret = ChainSecret(root: SymmetricKey(size: .bits256), transcript: Data(), suite: suite, generation: 1)
            try devices.meet(name, identity, secret, key: "k", at: Date())
        }
        #expect(try KnownDevices(store, before).secrets.count == 2)
        let after = try KnownDevices(store, .test(SuitePolicy(offered: [.madeUp])))
        #expect(after.secrets.map(\.device) == ["new"])
        // Who the device is stays known.
        #expect(after["old"]?.identity == identity)
    }

    /// The Keychain cannot be written. Nothing is used that was not stored.
    @Test func whatCannotBeStoredDoesNotCount() throws {
        let store = SecretBox()
        var devices = try KnownDevices(store, .quick)
        let secret = ChainSecret(root: SymmetricKey(size: .bits256), transcript: Data(), suite: .quick, generation: 1)
        try devices.meet("x", IdentityFingerprint(derivation: 1, hash: Data()), secret, key: "k", at: Date())
        store.isLocked = true
        #expect(throws: (any Error).self) { try devices.advance("x", after: secret, key: "k") }
        #expect(devices.secrets.map(\.secret) == [secret])
    }
}

extension ChainSecret {
    /// Whether somebody who has this secret can work out the other one.
    fileprivate func leads(to other: ChainSecret, _ suite: Suite) -> Bool {
        var secret = self
        while secret.generation < other.generation {
            secret = secret.next(suite)
            if secret == other { return true }
        }
        return false
    }
}
