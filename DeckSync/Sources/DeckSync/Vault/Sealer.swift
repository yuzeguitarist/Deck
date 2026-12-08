// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import CryptoKit
public import Foundation

public enum SealError: Error, Equatable {
    case malformed
    /// Sealed by a newer Deck in a new way.
    case unknownVersion(UInt8)
    /// Sealed with a key that this device does not have, or not yet.
    case unknownKey(VaultKey.ID)
    /// Changed, or moved to another record.
    case rejected
}

/// Turns documents into bytes that say nothing to anyone without the key: not what they
/// are, not which clip they belong to, and only roughly how long they are.
public struct Sealer: Sendable {
    private static let version: UInt8 = 1
    private static let keyIDLength = 16

    public let key: VaultKey
    private let names: SymmetricKey

    public init(key: VaultKey) {
        self.key = key
        names = key.derive(.names)
    }

    /// The name of a record. Equal on all devices and not to be traced back to the content.
    public func name(of document: DocumentKey) -> String {
        var message = Data([document.kind.rawValue])
        message.append(Data(document.id.utf8))
        return name(of: message)
    }

    /// The name of the record with the large data of one copy of a clip.
    func name(of blob: Replica.Blob) -> String {
        var message = Data([0])
        for number in [blob.stamp.time, blob.stamp.device] { withUnsafeBytes(of: number.bigEndian) { message.append(contentsOf: $0) } }
        message.append(Data(blob.id.utf8))
        return name(of: message)
    }

    private func name(of message: Data) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: message, using: names).prefix(20)).hex
    }

    /// Seals `plain` so that it opens only under `name`.
    public func seal(_ plain: Data, as name: String, for purpose: VaultKey.Purpose = .records) throws -> Data {
        let aad = Data(name.utf8)
        let box = try AES.GCM.seal(
            Padding.pack(plain), using: key.derive(purpose, salt: aad), authenticating: aad)
        guard let combined = box.combined, let keyID = Data(hex: key.id) else { throw SealError.malformed }
        var sealed = Data([Self.version])
        sealed.append(keyID)
        sealed.append(combined)
        return sealed
    }

    public func open(_ sealed: Data, as name: String, for purpose: VaultKey.Purpose = .records) throws(SealError) -> Data {
        guard let version = sealed.first, sealed.count > 1 + Self.keyIDLength else { throw .malformed }
        guard version == Self.version else { throw .unknownVersion(version) }
        let body = sealed.dropFirst()
        let keyID = Data(body.prefix(Self.keyIDLength)).hex
        guard keyID == key.id else { throw .unknownKey(keyID) }
        let aad = Data(name.utf8)
        guard let box = try? AES.GCM.SealedBox(combined: body.dropFirst(Self.keyIDLength)),
            let packed = try? AES.GCM.open(box, using: key.derive(purpose, salt: aad), authenticating: aad),
            let plain = Padding.unpack(packed)
        else { throw .rejected }
        return plain
    }
}

extension Data {
    init?(hex: String) {
        let digits = Array(hex.utf8)
        guard digits.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = Character(UnicodeScalar(digits[index])).hexDigitValue,
                let low = Character(UnicodeScalar(digits[index + 1])).hexDigitValue
            else { return nil }
            bytes.append(UInt8(high << 4 | low))
        }
        self = Data(bytes)
    }
}
