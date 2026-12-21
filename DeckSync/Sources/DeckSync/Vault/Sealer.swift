// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
public import Foundation

public enum SealError: Error, Equatable {
    case malformed
    /// Sealed by a newer Deck in a new way.
    case unknownVersion(UInt8)
    case unknownSuite(SuiteID)
    /// Sealed in a way that is no longer trusted.
    case refusedSuite(SuiteID)
    /// Sealed with a key that this device does not have, or not yet.
    case unknownKey(VaultKey.ID)
    /// Changed, or moved to another record.
    case rejected
}

/// Turns documents into bytes that say nothing to anyone without the key: not what they
/// are, not which clip they belong to, and only roughly how long they are.
///
/// Everything sealed begins with the version of this format, the suite and the id of the key, so that a
/// reader knows what it needs. Then come a random nonce and the encrypted content. All of that and
/// the name are authenticated.
public struct Sealer: Sendable {
    public enum Purpose: String, Sendable {
        case records, blobs, relay, keyboard

        /// Hard cap on unpacked plaintext bytes per purpose.
        var maxPlaintextLength: Int {
            switch self {
            case .records, .relay: 4 * 1024 * 1024
            case .blobs: Clip.Blob.partSizes.upperBound
            case .keyboard: 512 * 1024
            }
        }
    }

    private static let version: UInt8 = 2
    private static let keyIDLength = 32
    private static let headerLength = 1 + 2 + keyIDLength

    public let key: VaultKey
    private let keyID: Data
    private let names: SymmetricKey
    private let profile: CryptoProfile

    public init(key: VaultKey) { self.init(key: key, profile: .standard) }

    init(key: VaultKey, profile: CryptoProfile) {
        self.key = key
        self.profile = profile
        keyID = Data(hex: key.id) ?? Data()
        names = key.names
    }

    /// The suite that this device seals with.
    var suite: SuiteID { profile.storage.current }

    /// The name of a record. Equal on all devices and not to be traced back to the content.
    public func name(of document: DocumentKey) -> String {
        var message = Data([document.kind.rawValue])
        message.append(Data(document.id.utf8))
        return name(of: message)
    }

    /// The name of a keyboard personalization record. Domain-separated from document and blob names.
    public func keyboardName(of id: String) -> String {
        var message = Data([4])
        message.append(Data(id.utf8))
        return name(of: message)
    }

    /// The name of the record with part `part` of the large data of one copy of a clip.
    func name(of blob: Replica.Blob, part: Int) -> String {
        var message = Data([0])
        for number in [blob.stamp.time, blob.stamp.device] { withUnsafeBytes(of: number.bigEndian) { message.append(contentsOf: $0) } }
        withUnsafeBytes(of: UInt32(truncatingIfNeeded: part).bigEndian) { message.append(contentsOf: $0) }
        message.append(Data(blob.id.utf8))
        return name(of: message)
    }

    private func name(of message: Data) -> String {
        Data(HMAC<SHA384>.authenticationCode(for: message, using: names).prefix(20)).hex
    }

    /// Seals `plain` so that it opens only under `name`.
    ///
    /// - Parameter compressing: Off for parts of an original: their content is mostly compressed already, and
    ///   compressing takes three times their size in memory.
    public func seal(_ plain: Data, as name: String, for purpose: Purpose = .records, compressing: Bool = true) throws -> Data {
        guard let suite = profile[suite] else { throw SealError.malformed }
        let nameUTF8 = name.utf8
        var aad = Data(capacity: Self.headerLength + nameUTF8.count)
        aad.append(Self.version)
        aad.append(suite.id.rawValue)
        aad.append(keyID)
        let headerEnd = aad.endIndex
        aad.append(contentsOf: nameUTF8)
        let nonce = try Data.random(suite.cipher.nonceLength)
        let sealed = try suite.cipher.seal(
            Padding.pack(plain, compressing: compressing), recordKey(purpose, suite, name), nonce: nonce, authenticating: aad)
        var result = Data(capacity: Self.headerLength + nonce.count + sealed.count)
        result.append(aad[aad.startIndex..<headerEnd])
        result.append(nonce)
        result.append(sealed)
        return result
    }

    public func open(_ sealed: Data, as name: String, for purpose: Purpose = .records) throws(SealError) -> Data {
        let id = try Self.suite(of: sealed)
        guard let suite = profile[id] else { throw .unknownSuite(id) }
        guard profile.storage.allows(id) else { throw .refusedSuite(id) }
        let headerEnd = sealed.index(sealed.startIndex, offsetBy: Self.headerLength)
        let header = sealed[sealed.startIndex..<headerEnd]
        let keyIDStart = sealed.index(headerEnd, offsetBy: -Self.keyIDLength)
        // Runs for every record, so no text is made of the id.
        guard sealed[keyIDStart..<headerEnd] == keyID else { throw .unknownKey(Data(sealed[keyIDStart..<headerEnd]).hex) }
        let body = sealed[headerEnd..<sealed.endIndex]
        let length = suite.cipher.nonceLength
        guard body.count > length else { throw .rejected }
        let nonceEnd = body.index(body.startIndex, offsetBy: length)
        var aad = Data(capacity: Self.headerLength + name.utf8.count)
        aad.append(header)
        aad.append(contentsOf: name.utf8)
        guard let packed = try? suite.cipher.openSlice(
                body[nonceEnd..<body.endIndex], recordKey(purpose, suite, name),
                nonce: body[body.startIndex..<nonceEnd], authenticating: aad),
              let plain = Padding.unpack(packed, maxLength: purpose.maxPlaintextLength)
        else { throw .rejected }
        return plain
    }

    /// Every record has a key of its own.
    private func recordKey(_ purpose: Purpose, _ suite: Suite, _ name: String) -> SymmetricKey {
        key.derive(purpose.rawValue, with: suite, salt: Data(name.utf8))
    }

    private static func suite(of sealed: Data) throws(SealError) -> SuiteID {
        guard let version = sealed.first, sealed.count > headerLength else { throw .malformed }
        guard version == Self.version else { throw .unknownVersion(version) }
        return SuiteID(rawValue: UInt16(sealed[sealed.startIndex + 1]) << 8 | UInt16(sealed[sealed.startIndex + 2]))
    }

    /// Whether something was sealed in a way that this device would not use any more.
    public func isOutdated(_ sealed: Data) -> Bool { (try? Self.suite(of: sealed)).map { $0 != suite } ?? false }
}
