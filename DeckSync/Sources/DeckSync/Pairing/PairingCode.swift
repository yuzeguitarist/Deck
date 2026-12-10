// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

public enum PairingError: Error, Equatable {
    /// Not a code of Deck, or damaged.
    case malformed
    /// Made by a newer Deck.
    case newer
    case expired
    /// The device that shows the code was not found.
    case notFound
    /// Another device has used the code, or it is no longer shown.
    case used
}

/// What a device shows so that another one can join without iCloud, as a QR code or a link.
///
/// It has a secret for one connection and the fingerprint of the keys with which the host shows who it
/// is. The secret also gives the names under which the host is found, and is worth nothing when the
/// offer is over. After `deck://pair/` the link has, in base64url:
///
/// | Bytes | |
/// |---|---|
/// | 1 | Version, 1 |
/// | 4 | When it ends, in seconds since 1970 |
/// | 32 | The secret |
/// | 1 | The hash function of the fingerprint |
/// | 48 | The fingerprint |
/// | 4 | The beginning of the hash of the bytes before |
public struct PairingCode: Sendable, Equatable {
    private static let version: UInt8 = 1
    private static let prefix = "deck://pair/"
    private static let derivation: any KeyDerivation = .sha384
    /// The clocks of the devices may differ. The host ends the offer by its own.
    private static let tolerance: TimeInterval = 5 * 60

    public let expires: Date
    let secret: VaultKey
    let host: IdentityFingerprint

    /// - Parameter host: The keys of the device that shows the code.
    init(secret: VaultKey = VaultKey(), host: IdentityCard, expires: Date) {
        self.init(secret: secret, host: IdentityFingerprint(of: host, with: Self.derivation), expires: expires)
    }

    private init(secret: VaultKey, host: IdentityFingerprint, expires: Date) {
        self.secret = secret
        self.host = host
        self.expires = Date(timeIntervalSince1970: expires.timeIntervalSince1970.rounded(.down))
    }

    public var text: String {
        var bytes = Data([Self.version])
        withUnsafeBytes(of: UInt32(clamping: Int(expires.timeIntervalSince1970)).bigEndian) { bytes.append(contentsOf: $0) }
        bytes += secret.bytes + [host.derivation] + host.hash
        return Self.prefix + (bytes + Self.check(bytes)).base64URL
    }

    /// Whether a text is meant to be a code. It may still be wrong.
    public static func isCode(_ text: String) -> Bool { text.lowercased().hasPrefix(prefix) }

    public init(_ text: String, now: Date = Date()) throws(PairingError) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isCode(text), let bytes = Data(base64URL: String(text.dropFirst(Self.prefix.count))), let version = bytes.first else { throw .malformed }
        guard version <= Self.version else { throw .newer }
        let length = 1 + 4 + 32 + 1 + Self.derivation.length + 4
        guard version == Self.version, bytes.count == length, Self.check(bytes.dropLast(4)) == bytes.suffix(4), let secret = VaultKey(bytes: Data(bytes[5..<37]))
        else { throw .malformed }
        // The hash function can change without a new version.
        guard bytes[37] == Self.derivation.id else { throw .newer }
        self.init(
            secret: secret, host: IdentityFingerprint(derivation: bytes[37], hash: Data(bytes[38..<(length - 4)])),
            expires: Date(timeIntervalSince1970: Double(bytes[1..<5].reduce(0) { $0 << 8 | UInt32($1) })))
        guard now <= expires.addingTimeInterval(Self.tolerance) else { throw .expired }
    }

    private static func check(_ bytes: Data) -> Data { Data(derivation.hash(Data(bytes)).prefix(4)) }

    /// Whether the device at the other end of a connection is the one that shows the code. It has signed the
    /// connection with these keys.
    func isFromHost(_ card: IdentityCard) -> Bool { IdentityFingerprint(of: card, with: Self.derivation) == host }
}

extension Data {
    fileprivate var base64URL: String {
        base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    /// Nil also when there are letters that mean nothing.
    fileprivate init?(base64URL text: String) {
        let padded = text.replacing("-", with: "+").replacing("_", with: "/") + String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), data.base64URL == text else { return nil }
        self = data
    }
}
