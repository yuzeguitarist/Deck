// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The public keys of a device, each with the number of its algorithm.
struct IdentityCard: Hashable, Sendable, Codable {
    struct Key: Hashable, Sendable, Codable {
        let algorithm: UInt16
        let publicKey: Data
    }

    let keys: [Key]

    private static let mostKeys = 8
    private static let longestKey = 64 * 1024

    init(keys: [Key]) { self.keys = keys.sorted { $0.algorithm < $1.algorithm } }

    func key(_ algorithm: UInt16) -> Data? { keys.first { $0.algorithm == algorithm }?.publicKey }

    var encoded: Data {
        var writer = ByteWriter()
        writer.byte(UInt8(keys.count))
        for key in keys {
            writer.uint16(key.algorithm)
            writer.bytes(key.publicKey)
        }
        return writer.data
    }

    init(from reader: inout ByteReader) throws(WireError) {
        let count = try reader.byte()
        guard count > 0, count <= Self.mostKeys else { throw .malformed }
        var keys: [Key] = []
        for _ in 0..<count {
            let key = Key(algorithm: try reader.uint16(), publicKey: try reader.bytes())
            guard key.publicKey.count <= Self.longestKey, !keys.contains(where: { $0.algorithm == key.algorithm }) else { throw .malformed }
            keys.append(key)
        }
        self.init(keys: keys)
    }

    /// Whether all algorithms of a suite have signed, and all signatures are right. One alone is not
    /// enough.
    func hasSigned(_ statement: Data, with signatures: [Data], for purpose: IdentityPurpose, _ schemes: [any SignatureScheme]) -> Bool {
        guard !schemes.isEmpty, signatures.count == schemes.count else { return false }
        return zip(schemes, signatures).allSatisfy { scheme, signature in
            key(scheme.id).map { scheme.isValid(signature, for: statement, context: purpose.context, by: $0) } == true
        }
    }
}

/// What a signature of a device is for. It counts for nothing else.
enum IdentityPurpose: String {
    /// The device is at this end of the connection.
    case caller, host
    /// The keys of the device are others from now on.
    case succession

    var context: Data { Data("deck.identity.\(rawValue)".utf8) }
}

/// Names the keys of a device in a few bytes.
struct IdentityFingerprint: Hashable, Sendable, Codable {
    /// The hash function.
    let derivation: UInt8
    let hash: Data

    init(derivation: UInt8, hash: Data) {
        self.derivation = derivation
        self.hash = hash
    }

    init(of card: IdentityCard, with derivation: any KeyDerivation) {
        self.init(derivation: derivation.id, hash: derivation.hash(card.encoded))
    }
}

/// A device has new keys, and the old ones have signed them.
struct IdentitySuccession: Hashable, Sendable, Codable {
    let old: IdentityCard
    let new: IdentityCard
    /// Of the algorithms of `old`, in their order.
    let signatures: [Data]

    static func statement(old: IdentityCard, new: IdentityCard) -> Data { old.encoded + new.encoded }

    /// - Parameter schemes: All that this version of Deck knows. At least one of them has to be trusted, and
    ///   every one that is has to have signed.
    func isValid(_ schemes: [any SignatureScheme]) -> Bool {
        guard signatures.count == old.keys.count else { return false }
        let signed = zip(old.keys, signatures).compactMap { key, signature in
            schemes.first { $0.id == key.algorithm }.map {
                $0.isValid(signature, for: Self.statement(old: old, new: new), context: IdentityPurpose.succession.context, by: key.publicKey)
            }
        }
        return !signed.isEmpty && signed.allSatisfy { $0 }
    }
}
