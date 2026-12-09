// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CommonCrypto
import CryptoKit
import DeckPQ
import Foundation
import Testing

@testable import DeckSync

/// The portable algorithms against the official known answers, and against CryptoKit. `Vectors/` says
/// where the answers come from.
struct KnownAnswerTests {
    private struct Vectors: Decodable {
        struct Frodo: Decodable { let count: Int, seed, pk, sk, ct, ss: String }
        struct KEMKey: Decodable { let d, z, ek, dk: String }
        struct Encapsulation: Decodable { let ek: Data, m, c, k: String }
        struct Decapsulation: Decodable { let dk, c: Data, k, reason: String }
        struct SignatureKey: Decodable { let seed, pk, sk: String }
        struct Signing: Decodable { let sk, message, context: Data, rnd, signature: String }
        struct Verifying: Decodable { let pk, message, context, signature: Data, isValid: Bool, reason: String }
        struct HashKey: Decodable { let seeds, sk, pk: String }
        struct HashSigning: Decodable { let sk: String, message, context: Data, rnd, signature: String }
        /// The signature is the one that the key makes, with a few changes.
        struct HashSignature: Decodable {
            let sk, pk: String, message, context: Data, rnd: String, isValid: Bool, reason, hash: String, length: Int, changes: [[Int]], more: String
        }

        let frodo: [Frodo]
        let mlkemKeys: [KEMKey]
        let mlkemEncapsulation: [Encapsulation]
        let mlkemDecapsulation: [Decapsulation]
        let mldsaKeys: [SignatureKey]
        let mldsaSigning: [Signing]
        let mldsaVerifying: [Verifying]
        let slhdsaKeys: [HashKey]
        let slhdsaSigning: [HashSigning]
        let slhdsaSignatures: [HashSignature]
    }

    private let vectors: Vectors

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "known-answers", withExtension: "json", subdirectory: "Vectors"))
        let decoder = JSONDecoder()
        decoder.dataDecodingStrategy = .base64
        vectors = try decoder.decode(Vectors.self, from: Data(contentsOf: url))
    }

    private func hash(_ data: Data) -> String { Data(SHA256.hash(data: data)).hex }
    private func bytes(_ hex: String) throws -> Data { try #require(Data(hex: hex)) }
    private func secret(_ hex: String) throws -> SecretBytes { SecretBytes(try bytes(hex)) }

    private func shared(_ key: SymmetricKey) -> String { key.withUnsafeBytes { Data($0) }.hex }

    // MARK: FrodoKEM-1344-AES

    /// The generator that the files with known answers were made with: CTR_DRBG with AES-256.
    private struct KnownRandom {
        private var key = Data(count: 32), counter = Data(count: 16)

        init(seed: Data) { update(with: seed) }

        private mutating func block() -> Data {
            for index in (0..<16).reversed() {
                counter[index] &+= 1
                if counter[index] != 0 { break }
            }
            var block = Data(count: 16)
            _ = block.withUnsafeMutableBytes { target in
                counter.withUnsafeBytes { counter in
                    key.withUnsafeBytes { key in
                        CCCrypt(
                            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode), key.baseAddress, 32, nil,
                            counter.baseAddress, 16, target.baseAddress, 16, nil)
                    }
                }
            }
            return block
        }

        private mutating func update(with data: Data) {
            let stream = block() + block() + block()
            let mixed = Data(zip(stream, data).map { $0 ^ $1 })
            (key, counter) = (Data(mixed.prefix(32)), Data(mixed.suffix(16)))
        }

        mutating func next(_ count: Int) -> Data {
            var result = Data()
            while result.count < count { result += block() }
            update(with: Data(count: 48))
            return result.prefix(count)
        }
    }

    @Test func frodo() throws {
        #expect(vectors.frodo.count == 5)
        for answer in vectors.frodo {
            var random = KnownRandom(seed: try bytes(answer.seed))
            let coins = SecretBytes(random.next(Int(DECKPQ_FRODO1344_KEYPAIR_COINS)))
            var publicKey = Data()
            let secretKey = try SecretBytes(count: Int(DECKPQ_FRODO1344_SECRET_KEY)) { secret in
                publicKey = try Data(count: Int(DECKPQ_FRODO1344_PUBLIC_KEY)) { deckpq_frodo1344_keypair($0, secret, coins.pointer) }
            }
            #expect(hash(publicKey) == answer.pk && hash(secretKey.data) == answer.sk, "count \(answer.count)")
            let result = try Frodo1344Agreement.encapsulate(to: publicKey, coins: SecretBytes(random.next(Int(DECKPQ_FRODO1344_ENCAPSULATE_COINS))))
            #expect(hash(result.ciphertext) == answer.ct && shared(result.shared) == answer.ss, "count \(answer.count)")
            #expect(shared(try Frodo1344Agreement.open(result.ciphertext, with: secretKey)) == answer.ss, "count \(answer.count)")

            // A changed ciphertext gives another secret, and no error that says so.
            var changed = result.ciphertext
            changed[10_000] ^= 1
            #expect(shared(try Frodo1344Agreement.open(changed, with: secretKey)) != answer.ss)
        }
    }

    // MARK: ML-KEM-1024

    @Test func mlkem() throws {
        #expect(vectors.mlkemKeys.count == 25 && vectors.mlkemEncapsulation.count == 8 && vectors.mlkemDecapsulation.count == 6)
        for answer in vectors.mlkemKeys {
            let coins = try secret(answer.d + answer.z)
            var publicKey = Data()
            let secretKey = try SecretBytes(count: Int(DECKPQ_MLKEM1024_SECRET_KEY)) { secret in
                publicKey = try Data(count: Int(DECKPQ_MLKEM1024_PUBLIC_KEY)) { deckpq_mlkem1024_keypair($0, secret, coins.pointer) }
            }
            #expect(hash(publicKey) == answer.ek && hash(secretKey.data) == answer.dk)
        }
        for answer in vectors.mlkemEncapsulation {
            let result = try MLKEM1024Agreement.encapsulate(to: answer.ek, coins: secret(answer.m))
            #expect(hash(result.ciphertext) == answer.c && shared(result.shared) == answer.k)
        }
        for answer in vectors.mlkemDecapsulation {
            let secretKey = SecretBytes(answer.dk)
            let shared = try Data(count: 32) { target in answer.c.withPointer { deckpq_mlkem1024_decapsulate(target, $0, secretKey.pointer) } }
            #expect(shared.hex == answer.k, "\(answer.reason)")
        }
        // Numbers that are too large are no key.
        #expect(throws: (any Error).self) {
            try MLKEM1024Agreement.encapsulate(to: Data(repeating: 0xFF, count: Int(DECKPQ_MLKEM1024_PUBLIC_KEY)), coins: .random(32))
        }
    }

    // MARK: ML-DSA-87

    @Test func mldsa() throws {
        #expect(vectors.mldsaKeys.count == 25 && vectors.mldsaSigning.count == 8 && vectors.mldsaVerifying.count == 5)
        for answer in vectors.mldsaKeys {
            let pair = try MLDSA87Scheme.keyPair(secret(answer.seed))
            #expect(hash(pair.publicKey) == answer.pk && hash(pair.secretKey.data) == answer.sk)
        }
        for answer in vectors.mldsaSigning {
            let signature = try MLDSA87Scheme.sign(answer.message, context: answer.context, with: SecretBytes(answer.sk), coins: secret(answer.rnd))
            #expect(hash(signature) == answer.signature)
        }
        #expect(vectors.mldsaVerifying.contains { $0.isValid })
        for usesSystem in [false, true] {
            let scheme = MLDSA87Scheme(usesSystem: usesSystem)
            for answer in vectors.mldsaVerifying {
                #expect(
                    scheme.isValid(answer.signature, for: answer.message, context: answer.context, by: answer.pk) == answer.isValid,
                    "\(answer.reason), CryptoKit: \(usesSystem)")
            }
        }
    }

    // MARK: SLH-DSA-SHA2-256f

    @Test func slhdsa() throws {
        #expect(vectors.slhdsaKeys.count == 10 && vectors.slhdsaSigning.count == 4 && vectors.slhdsaSignatures.count == 12)
        for answer in vectors.slhdsaKeys {
            let pair = try SLHDSA256fScheme.keyPair(secret(answer.seeds))
            #expect(pair.publicKey.hex == answer.pk && pair.secretKey.data.hex == answer.sk)
            #expect(try SLHDSA256fScheme().publicKey(of: pair.secretKey) == pair.publicKey)
        }
        for answer in vectors.slhdsaSigning {
            let signature = try SLHDSA256fScheme.sign(answer.message, context: answer.context, with: secret(answer.sk), coins: secret(answer.rnd))
            #expect(hash(signature) == answer.signature)
        }
        for answer in vectors.slhdsaSignatures {
            var signature = try SLHDSA256fScheme.sign(answer.message, context: answer.context, with: secret(answer.sk), coins: secret(answer.rnd))
            for change in answer.changes { signature[change[0]] = UInt8(change[1]) }
            signature = Data((signature + (try bytes(answer.more))).prefix(answer.length))
            #expect(hash(signature) == answer.hash, "\(answer.reason)")
            let isValid = SLHDSA256fScheme().isValid(signature, for: answer.message, context: answer.context, by: try bytes(answer.pk))
            #expect(isValid == answer.isValid, "\(answer.reason)")
        }
    }

    // MARK: CryptoKit and the portable code

    /// A key that one of them made works with the other one.
    @Test func bothImplementationsOfMLKEMAgree() throws {
        guard #available(macOS 26, iOS 26, *) else { return }
        let sides = [MLKEM1024Agreement(usesSystem: true), MLKEM1024Agreement(usesSystem: false)]
        for (maker, user) in [(0, 1), (1, 0), (0, 0), (1, 1)] {
            let key = try sides[maker].makeKey()
            let result = try sides[user].encapsulate(to: key.publicKey)
            #expect(try key.open(result.ciphertext) == result.shared, "\(maker) and \(user)")
        }
        for _ in 0..<20 {
            let coins = try SecretBytes.random(64)
            let system = try MLKEM1024.PrivateKey(seedRepresentation: coins.data, publicKey: nil)
            #expect(try MLKEM1024Agreement.makeKey(coins: coins).publicKey == system.publicKey.rawRepresentation)
        }
    }

    @Test func bothImplementationsOfMLDSAAgree() throws {
        guard #available(macOS 26, iOS 26, *) else { return }
        let sides = [MLDSA87Scheme(usesSystem: true), MLDSA87Scheme(usesSystem: false)]
        for (signer, reader) in [(0, 1), (1, 0)] {
            let key = try sides[signer].makeKey()
            let publicKey = try sides[reader].publicKey(of: key)
            #expect(try publicKey == MLDSA87.PrivateKey(seedRepresentation: key.data.dropFirst(), publicKey: nil).publicKey.rawRepresentation)
            let signature = try sides[signer].sign(Data([1, 2]), context: Data([3]), with: key)
            #expect(sides[reader].isValid(signature, for: Data([1, 2]), context: Data([3]), by: publicKey))
            #expect(!sides[reader].isValid(signature, for: Data([1, 2]), context: Data([4]), by: publicKey))
            #expect(!sides[reader].isValid(signature, for: Data([1]), context: Data([3]), by: publicKey))
        }
    }

    /// The devices of a person can have different systems.
    @Test func aDeviceWithAnOlderSystemConnects() throws {
        let (new, old) = (CryptoProfile.make(usesEnclave: false), CryptoProfile.make(usesEnclave: false, usesSystem: false))
        let key = VaultKey()
        for (caller, host) in [(new, old), (old, new)] {
            let call = try NearbyHandshake.Caller(key: key, profile: caller)
            let answer = try NearbyHandshake.Host(call.call, keys: [key], profile: host)
            guard case .agree(let agreeing) = try call.take(answer.answer) else { throw HandshakeError.rejected }
            let (accepted, opened) = try answer.accept(agreeing.offer)
            #expect(try agreeing.finish(accepted).root == opened.root)
        }
        let (mine, theirs) = (try #require(new[.aes]), try #require(old[.aes]))
        let identity = try DeviceIdentity(mine.signatures)
        let signatures = try identity.sign(Data([1]), for: .host, mine.signatures)
        #expect(identity.card.hasSigned(Data([1]), with: signatures, for: .host, theirs.signatures))
    }

    // MARK: Time

    @Test(.measurement) func howLongEverythingTakes() throws {
        func time(_ name: String, _ count: Int = 9, _ work: () throws -> Void) rethrows {
            var times: [Duration] = []
            for _ in 0..<count { times.append(try ContinuousClock().measure(work)) }
            print("  \(name): \(times.sorted()[count / 2].formatted(.units(allowed: [.microseconds])))")
        }
        print("on this Mac, the median:")
        for (name, agreement) in [
            ("X25519", X25519Agreement() as any KeyAgreement), ("ML-KEM-1024", MLKEM1024Agreement()), ("ML-KEM-1024, portable", MLKEM1024Agreement(usesSystem: false)),
            ("FrodoKEM-1344", Frodo1344Agreement()),
        ] {
            let key = try agreement.makeKey()
            let result = try agreement.encapsulate(to: key.publicKey)
            try time("\(name), make a key") { _ = try agreement.makeKey() }
            try time("\(name), encapsulate") { _ = try agreement.encapsulate(to: key.publicKey) }
            try time("\(name), open") { _ = try key.open(result.ciphertext) }
        }
        for (name, scheme) in [
            ("ML-DSA-87", MLDSA87Scheme() as any SignatureScheme), ("ML-DSA-87, portable", MLDSA87Scheme(usesSystem: false)), ("SLH-DSA-SHA2-256f", SLHDSA256fScheme()),
        ] {
            let key = try scheme.makeKey()
            let publicKey = try scheme.publicKey(of: key)
            let signature = try scheme.sign(Data(count: 48), context: Data(), with: key)
            try time("\(name), make a key") { _ = try scheme.makeKey() }
            try time("\(name), sign", 5) { _ = try scheme.sign(Data(count: 48), context: Data(), with: key) }
            time("\(name), check") { #expect(scheme.isValid(signature, for: Data(count: 48), context: Data(), by: publicKey)) }
        }
    }
}
