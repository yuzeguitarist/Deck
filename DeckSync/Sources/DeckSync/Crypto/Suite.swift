// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The number of a suite. It is in everything that was made with it and is never given to another one.
public struct SuiteID: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    // For connections.
    static let aes = SuiteID(rawValue: 0x0101)
    static let chaCha = SuiteID(rawValue: 0x0102)
    // For what is stored in iCloud. There is nobody to agree with and nobody to sign for.
    static let storageAES = SuiteID(rawValue: 0x0201)
    static let storageChaCha = SuiteID(rawValue: 0x0202)
}

/// Algorithms that are used together. The code that uses them knows a suite and no algorithm, so a new
/// algorithm is one type and one entry in `CryptoProfile.registry`.
struct Suite: Sendable {
    let id: SuiteID
    /// Of the suites that two devices have in common the strongest is used.
    let strength: Int
    var agreements: [any KeyAgreement] = []
    var signatures: [any SignatureScheme] = []
    let derivation: any KeyDerivation
    let cipher: any Cipher

    /// The name of a key that is derived with this suite. No two uses have the same.
    func label(_ name: String) -> Data { Data("deck.\(String(id.rawValue, radix: 16)).\(name)".utf8) }

    var publicKeyLength: Int { agreements.reduce(0) { $0 + $1.publicKeyLength } }
    var ciphertextLength: Int { agreements.reduce(0) { $0 + $1.ciphertextLength } }
}

/// What this build does with the suites that it knows. A suite goes from `offered` to `accepted` and
/// then out of both, which takes it out of use.
struct SuitePolicy: Sendable, Equatable {
    /// What this device proposes and writes with, the preferred one first.
    var offered: [SuiteID]
    /// What it still works with when another device has nothing better, and still reads.
    var accepted: [SuiteID] = []

    var all: [SuiteID] { offered + accepted }
    var current: SuiteID { offered[0] }
    func allows(_ id: SuiteID) -> Bool { all.contains(id) }
}

/// The suites of this build and what it does with them.
struct CryptoProfile: Sendable {
    private var suites: [SuiteID: Suite]
    var connections: SuitePolicy
    var storage: SuitePolicy

    init(suites: [Suite], connections: SuitePolicy, storage: SuitePolicy) {
        self.suites = Dictionary(uniqueKeysWithValues: suites.map { ($0.id, $0) })
        self.connections = connections
        self.storage = storage
    }

    static let standard = make(usesEnclave: true)

    static func make(usesEnclave: Bool, usesSystem: Bool = true) -> CryptoProfile {
        CryptoProfile(
            suites: registry(usesEnclave: usesEnclave, usesSystem: usesSystem),
            connections: SuitePolicy(offered: [.aes, .chaCha]), storage: SuitePolicy(offered: [.storageAES], accepted: [.storageChaCha]))
    }

    /// All suites that this version of Deck knows. One that is taken out of use stays here, so that old
    /// data and old devices are recognized.
    static func registry(usesEnclave: Bool, usesSystem: Bool) -> [Suite] {
        let agreements: [any KeyAgreement] = [X25519Agreement(), MLKEM1024Agreement(usesSystem: usesSystem), Frodo1344Agreement()]
        let signatures: [any SignatureScheme] = [MLDSA87Scheme(usesSystem: usesSystem, usesEnclave: usesEnclave), SLHDSA256fScheme()]
        return [
            Suite(id: .aes, strength: 1, agreements: agreements, signatures: signatures, derivation: .sha384, cipher: AESGCMCipher()),
            Suite(id: .chaCha, strength: 1, agreements: agreements, signatures: signatures, derivation: .sha384, cipher: ChaChaPolyCipher()),
            Suite(id: .storageAES, strength: 1, derivation: .sha384, cipher: AESGCMCipher()),
            Suite(id: .storageChaCha, strength: 1, derivation: .sha384, cipher: ChaChaPolyCipher()),
        ]
    }

    /// All suites, also those that are out of use.
    var known: [SuiteID] { suites.keys.sorted { $0.rawValue < $1.rawValue } }

    /// Nil for one that only a newer Deck knows.
    subscript(_ id: SuiteID) -> Suite? { suites[id] }

    /// The suite that two devices use, from what both say that they can do: the strongest in common, and
    /// of equal ones the one that the caller prefers. Both work it out, and whoever gets another result
    /// ends the connection.
    func choice(caller: [SuiteID], host: [SuiteID]) -> Suite? {
        let common = caller.filter(host.contains).compactMap { suites[$0] }
        return common.max { $0.strength < $1.strength }.flatMap { best in common.first { $0.strength == best.strength } }
    }
}
