// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import Testing

@testable import DeckSync

struct HandshakeTests {
    typealias Handshake = NearbyHandshake

    /// Takes all messages from one side to the other.
    ///
    /// - Parameter change: Somebody in between may change them: 0 is the call, 3 the last answer.
    private func shake(
        _ key: VaultKey = VaultKey(), caller: CryptoProfile = .quick, host: CryptoProfile = .quick, callerKnows: [Handshake.Known] = [],
        hostKnows: [Handshake.Known] = [], change: (Int, Data) -> Data = { $1 }
    ) throws -> (caller: Handshake.Opened, host: Handshake.Opened) {
        let call = try Handshake.Caller(key: key, profile: caller, known: callerKnows)
        let answer = try Handshake.Host(change(0, call.call), keys: [VaultKey(), key], profile: host, known: hostKnows)
        switch try call.take(change(1, answer.answer)) {
        case .opened(let opened): return (opened, try #require(answer.opened))
        case .agree(let agreeing):
            guard answer.opened == nil else { throw HandshakeError.rejected }
            let (accepted, opened) = try answer.accept(change(2, agreeing.offer))
            return (try agreeing.finish(change(3, accepted)), opened)
        }
    }

    private func expectTalk(_ pair: (caller: Handshake.Opened, host: Handshake.Opened)) throws {
        var (a, b) = (pair.caller.session, pair.host.session)
        #expect(a.transcript == b.transcript && pair.caller.suite.id == pair.host.suite.id)
        #expect(try b.open(a.seal(Data([1]))) == Data([1]))
        #expect(try a.open(b.seal(Data([2]))) == Data([2]))
        #expect(ChainSecret(root: pair.caller.root, transcript: a.transcript, suite: pair.caller.suite, generation: 1)
            == ChainSecret(root: pair.host.root, transcript: b.transcript, suite: pair.host.suite, generation: 1))
    }

    @Test func theSuiteOfTheAppWorksWithBothCiphers() throws {
        for (policy, suite) in [(SuitePolicy(offered: [.aes, .chaCha]), SuiteID.aes), (SuitePolicy(offered: [.chaCha, .aes]), .chaCha)] {
            let pair = try shake(caller: .test(policy), host: .real)
            #expect(pair.caller.suite.id == suite && pair.host.suite.id == suite)
            try expectTalk(pair)
        }
        let suite = try #require(CryptoProfile.standard[.aes])
        #expect(suite.agreements.map(\.id) == [1, 2, 3] && suite.signatures.map(\.id) == [1, 2] && suite.derivation.length == 48)
        // X25519, ML-KEM-1024 and FrodoKEM-1344, each with the code of the message.
        #expect(suite.offerLength == 32 + 1568 + 21_520 + 48 && suite.acceptedLength == 32 + 1568 + 21_696 + 48)
    }

    @Test func theAppsCanShowWhatIsInUse() {
        #expect(SuiteSummary.nearby.map(\.id) == [.aes, .chaCha])
        #expect(SuiteSummary.nearby.first?.agreements == ["X25519", "ML-KEM-1024", "FrodoKEM-1344-AES"])
        #expect(SuiteSummary.nearby.first?.signatures == ["ML-DSA-87", "SLH-DSA-SHA2-256f"])
        #expect(SuiteSummary.nearby.map(\.cipher) == ["AES-256-GCM", "ChaCha20-Poly1305"])
        #expect(SuiteSummary.cloud.map { [$0.hash, $0.cipher] } == [["SHA-384", "AES-256-GCM"]])
        #expect(SuiteSummary.cloud.allSatisfy { $0.agreements.isEmpty && $0.signatures.isEmpty })
        let profile = CryptoProfile.test(SuitePolicy(offered: [.quick, .chaCha, .aes, .madeUp]))
        #expect(SuiteSummary.offered(profile, \.connections).map(\.id) == [.madeUp, .chaCha, .aes, .quick])
    }

    /// Another key agreement, signature, hash function and cipher: one entry in the registry.
    @Test func aSuiteWithOtherAlgorithmsNeedsNoOtherHandshake() throws {
        let new = CryptoProfile.test(SuitePolicy(offered: [.madeUp, .quick]))
        let pair = try shake(caller: new, host: new)
        #expect(pair.caller.suite.id == .madeUp)
        try expectTalk(pair)
        // A device that does not know it yet.
        let old = try shake(caller: new, host: .quick)
        #expect(old.caller.suite.id == .quick)
        try expectTalk(old)
        try expectTalk(try shake(caller: .quick, host: new))
    }

    @Test func framesOpenOnceAndInOrder() throws {
        let pair = try shake()
        var (caller, host) = (pair.caller.session, pair.host.session)
        let frames = try (0..<3).map { try caller.seal(Data([UInt8($0)])) }
        #expect(throws: (any Error).self) { try host.open(frames[1]) }
        for (index, frame) in frames.enumerated() { #expect(try host.open(frame) == Data([UInt8(index)])) }
        #expect(throws: (any Error).self) { try host.open(frames[2]) }
        #expect(throws: (any Error).self) { try caller.open(frames[0]) }
        #expect(try caller.open(host.seal(Data([9]))) == Data([9]))
        var other = try shake().host.session
        #expect(throws: (any Error).self) { try other.open(frames[0]) }
    }

    /// Whoever gets into a device has what it has in memory then. That opens nothing that came before.
    @Test func whatIsInMemoryOpensNoEarlierFrame() throws {
        let pair = try shake()
        var (caller, host) = (pair.caller.session, pair.host.session)
        let frames = try (0..<50).map { try caller.seal(Data([UInt8($0)])) }
        var stolen: [NearbySession] = []
        for frame in frames {
            _ = try host.open(frame)
            stolen.append(host)
        }
        for (index, var session) in stolen.enumerated() {
            for (number, frame) in frames.prefix(index + 1).enumerated() {
                #expect(throws: (any Error).self) { try session.open(frame) }
                #expect(throws: (any Error).self, "the key of frame \(number) is still there") { try session.open(frame, number: UInt64(number)) }
            }
            if index + 1 < frames.count { #expect(try session.open(frames[index + 1]) == Data([UInt8(index + 1)])) }
        }
    }

    /// The result is safe as long as one part of it is: with everything but one secret nobody gets it.
    @Test func theResultNeedsEverySecret() throws {
        let suite = try #require(CryptoProfile.real[.aes])
        let secrets = (0..<3).map { _ in SymmetricKey(size: .bits256) }
        let salt = SymmetricKey(size: .bits256)
        let right = Handshake.combined(secrets, salt: salt, suite)
        #expect(Handshake.combined(secrets, salt: salt, suite) == right)
        #expect(Handshake.combined(secrets, salt: SymmetricKey(size: .bits256), suite) != right)
        #expect(Handshake.combined(secrets.reversed(), salt: salt, suite) != right)
        for index in secrets.indices {
            var others = secrets
            others[index] = SymmetricKey(size: .bits256)
            #expect(Handshake.combined(others, salt: salt, suite) != right)
        }
    }

    /// A stranger is turned away by the first message, which is short. No key is made for them, and they
    /// get no answer.
    @Test func strangersCostNothing() throws {
        struct Expensive: KeyAgreement {
            let id: UInt16 = 0xFFFF, name = "", publicKeyLength = 1, ciphertextLength = 1
            func makeKey() throws -> AgreementKey { fatalError("a key was made for a stranger") }
            func encapsulate(to publicKey: Data) throws -> (ciphertext: Data, shared: SymmetricKey) { fatalError("a key was used for a stranger") }
        }
        let suite = Suite(id: .quick, strength: 0, agreements: [Expensive()], signatures: [], derivation: .sha384, cipher: AESGCMCipher())
        let profile = CryptoProfile(suites: [suite], connections: SuitePolicy(offered: [.quick]), storage: SuitePolicy(offered: [.quick]))
        let call = try Handshake.Caller(key: VaultKey(), profile: profile).call
        #expect(call.count < 200)
        #expect(throws: HandshakeError.rejected) { try Handshake.Host(call, keys: [VaultKey(), VaultKey()], profile: profile) }
        #expect(throws: HandshakeError.rejected) { try Handshake.Host(call, keys: [], profile: profile) }
        for start in [Data([2, 0, 10]), Data([Handshake.version, 4, 1]), Data([Handshake.version, 255, 255]), Data([Handshake.version])] {
            #expect(throws: HandshakeError.malformed) { try Handshake.length(start) }
        }
        for length in 0..<call.count { #expect(throws: (any Error).self) { try Handshake.Host(call.prefix(length), keys: [VaultKey()], profile: profile) } }
    }

    @Test func everyChangedByteEndsIt() throws {
        let key = VaultKey()
        var lengths: [Int: Int] = [:]
        _ = try shake(key) { lengths[$0] = $1.count; return $1 }
        #expect(lengths.count == 4)
        for (message, length) in lengths {
            for index in 0..<length {
                #expect(throws: (any Error).self, "byte \(index) of message \(message)") {
                    try shake(key) { number, data in
                        guard number == message else { return data }
                        var data = data
                        data[index] ^= 1
                        return data
                    }
                }
            }
            #expect(throws: (any Error).self) { try shake(key) { $0 == message ? $1.dropLast() : $1 } }
        }
        // The real suite, at a few places of its long messages.
        for message in [2, 3] {
            #expect(throws: HandshakeError.rejected) {
                try shake(key, caller: .real, host: .real) { number, data in
                    guard number == message else { return data }
                    var data = data
                    data[data.count / 2] ^= 1
                    return data
                }
            }
        }
    }

    /// Somebody in between wants both to use a weaker suite than they could.
    @Test func nobodyCanMakeThemChooseAWeakerSuite() throws {
        let key = VaultKey()
        let both = CryptoProfile.test(SuitePolicy(offered: [.madeUp, .quick]))
        #expect(try shake(key, caller: both, host: both).caller.suite.id == .madeUp)

        // Leaves the stronger suite out of the call: FF 02 becomes a number that nobody knows.
        #expect(throws: HandshakeError.rejected) {
            try shake(key, caller: both, host: both) { number, data in
                number == 0 ? data.replacingFirst(Data([0xFF, 0x02]), with: Data([0xFF, 0x77])) : data
            }
        }
        // Changes the answer of a host that can do no better, so that the caller believes it chose by itself.
        #expect(throws: HandshakeError.rejected) {
            try shake(key, caller: both, host: both) { number, data in
                number == 1 ? data.replacingFirst(Data([0xFF, 0x02]), with: Data([0xFF, 0x77])) : data
            }
        }
        // A host that has the key and could do better, and chose the weaker one all the same.
        let call = try Handshake.Caller(key: key, profile: both)
        var body = Data([2, 0xFF, 0x02, 0xFF, 0x01, 0xFF, 0x01]) + Data(count: 32) + [0]
        body = Data([Handshake.version, 0, UInt8(body.count + 48)]) + body
        let code = KeyDerivation384.code(for: call.call + body, with: key.derive("answer", with: .quick))
        #expect(throws: HandshakeError.rejected) { try call.take(body + code) }
        // The same from a host that honestly can do no better is right.
        var honest = Data([1, 0xFF, 0x01, 0xFF, 0x01]) + Data(count: 32) + [0]
        honest = Data([Handshake.version, 0, UInt8(honest.count + 48)]) + honest
        guard case .agree = try call.take(honest + KeyDerivation384.code(for: call.call + honest, with: key.derive("answer", with: .quick))) else {
            Issue.record("an honest answer was not taken")
            return
        }
    }

    private enum KeyDerivation384 {
        static func code(for message: Data, with key: SymmetricKey) -> Data { HashDerivation<SHA384>(id: 1, name: "").code(for: message, with: key) }
    }

    /// A suite goes from offered to accepted to refused.
    @Test func aSuiteIsTakenOutOfUse() throws {
        let key = VaultKey()
        let (old, between, new) = (
            CryptoProfile.test(SuitePolicy(offered: [.quick])), CryptoProfile.test(SuitePolicy(offered: [.madeUp], accepted: [.quick])),
            CryptoProfile.test(SuitePolicy(offered: [.madeUp]))
        )
        // Whoever calls, the old device still gets through while the suite is accepted.
        for (caller, host) in [(old, between), (between, old)] { #expect(try shake(key, caller: caller, host: host).host.suite.id == .quick) }
        #expect(try shake(key, caller: between, host: new).host.suite.id == .madeUp)
        for (caller, host) in [(old, new), (new, old)] {
            #expect(throws: HandshakeError.noCommonSuite) { try shake(key, caller: caller, host: host) }
        }
        // A suite that only a newer Deck knows is skipped.
        let older = CryptoProfile(suites: [.quick], connections: SuitePolicy(offered: [.quick]), storage: SuitePolicy(offered: [.quick]))
        let newer = CryptoProfile.test(SuitePolicy(offered: [.madeUp, .quick]))
        for (caller, host) in [(newer, older), (older, newer)] { #expect(try shake(key, caller: caller, host: host).host.suite.id == .quick) }
    }

    // MARK: Resuming

    private func secret(_ suite: Suite = .quick, generation: Int = 1) -> ChainSecret {
        ChainSecret(root: SymmetricKey(size: .bits256), transcript: Data(), suite: suite, generation: generation)
    }

    @Test func knownDevicesSkipThePublicKeys() throws {
        let key = VaultKey()
        let (mine, others) = (secret(), (0..<5).map { Handshake.Known(device: "other \($0)", secret: secret()) })
        var sizes: [Int] = []
        var messages: [Data] = []
        for _ in 0..<2 {
            let pair = try shake(
                key, callerKnows: others.prefix(2) + [.init(device: "mac", secret: mine)], hostKnows: others.suffix(2) + [.init(device: "phone", secret: mine)]
            ) {
                sizes.append($1.count)
                messages.append($1)
                return $1
            }
            #expect(pair.caller.resumed == .init(device: "mac", secret: mine) && pair.host.resumed == .init(device: "phone", secret: mine))
            try expectTalk(pair)
        }
        #expect(sizes.count == 4 && sizes[0] + sizes[1] < 260, "\(sizes)")
        // Two connections of the same devices have nothing in common that somebody could see.
        #expect(Set(messages[0].windows(16)).intersection(messages[2].windows(16)).isEmpty)
        #expect(Set(messages[1].windows(16)).intersection(messages[3].windows(16)).isEmpty)
    }

    @Test func resumingNeedsBothSecrets() throws {
        let mine = secret()
        let known = [Handshake.Known(device: "x", secret: mine)]
        // The shared secret is another one.
        let call = try Handshake.Caller(key: VaultKey(), profile: .quick, known: known).call
        #expect(throws: HandshakeError.rejected) { try Handshake.Host(call, keys: [VaultKey()], profile: .quick, known: known) }
        // The secret of the two devices is another one: they begin anew.
        let pair = try shake(callerKnows: known, hostKnows: [.init(device: "x", secret: secret())])
        #expect(pair.caller.resumed == nil && pair.host.resumed == nil)
        // The same secrets give other keys every time.
        var (first, second) = (try shake(callerKnows: known, hostKnows: known).caller.session, try shake(callerKnows: known, hostKnows: known).host.session)
        #expect(throws: (any Error).self) { try second.open(first.seal(Data([1]))) }
    }

    @Test func theNewestSecretThatBothHaveIsUsed() throws {
        let old = secret()
        let new = old.next(.quick)
        let newest = new.next(.quick)
        func known(_ secrets: ChainSecret...) -> [Handshake.Known] { secrets.map { .init(device: "x", secret: $0) } }
        #expect(try shake(callerKnows: known(new, old), hostKnows: known(old, new)).host.resumed?.secret == new)
        #expect(try shake(callerKnows: known(newest, new), hostKnows: known(new, old)).caller.resumed?.secret == new)
        #expect(try shake(callerKnows: known(newest), hostKnows: known(new)).caller.resumed == nil)
    }

    /// The devices can do better than when they met, or a suite is out of use.
    @Test func aSecretOfAnotherSuiteIsNotUsed() throws {
        let known = [Handshake.Known(device: "x", secret: secret())]
        let both = CryptoProfile.test(SuitePolicy(offered: [.madeUp, .quick]))
        #expect(try shake(caller: both, host: .quick, callerKnows: known, hostKnows: known).host.resumed != nil)
        let better = try shake(caller: both, host: both, callerKnows: known, hostKnows: known)
        #expect(better.host.resumed == nil && better.host.suite.id == .madeUp)
    }
}

extension Data {
    fileprivate func replacingFirst(_ old: Data, with new: Data) -> Data {
        guard let range = range(of: old) else { return self }
        var copy = self
        copy.replaceSubrange(range, with: new)
        return copy
    }

    fileprivate func windows(_ length: Int) -> [Data] { (0...(count - length)).map { Data(self[(startIndex + $0)..<(startIndex + $0 + length)]) } }
}
