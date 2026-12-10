// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// Verifies Deck's independent Ed25519 release signature (`Deck.dmg.sig`, format `deck-update-v1`).
///
/// Paired with `UpdateSignature` (Apple Developer ID + pinned Team ID), this gives updates two
/// independent publisher trust roots and cryptographically binds version, filename, SHA-256, and
/// exact byte size to prevent release substitution or downgrade attacks.
enum UpdateReleaseSignature {
    static let format = "deck-update-v1"
    static let maxEnvelopeBytes: Int64 = 64 * 1024

    /// Base64-encoded 32-byte raw Ed25519 public keys keyed by `keyId`.
    static let pinnedPublicKeys: [String: String] = [
        "ed25519-2026-1": "6GZ35HFAaT2u2GYVnzrFG1Zvv/HqQSl80ihf+BQx8Wg="
    ]

    struct Envelope: Codable, Equatable, Sendable {
        let format: String
        let keyId: String
        let version: String
        let file: String
        let sha256: String
        let size: Int64
        let signature: String
    }

    enum VerificationError: Error, Equatable, Sendable {
        case invalidEnvelope
        case unsupportedFormat(String)
        case unknownKeyID(String)
        case invalidPublicKey
        case versionMismatch(expected: String, got: String)
        case fileMismatch(expected: String, got: String)
        case sha256Mismatch
        case sizeMismatch(expected: Int64, got: Int64)
        case invalidSignatureEncoding
        case signatureMismatch
    }

    static func canonicalMessage(
        version: String,
        fileName: String,
        sha256Hex: String,
        size: Int64
    ) -> Data {
        let normalizedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        let normalizedSHA = sha256Hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let payload = "\(format)\nversion=\(normalizedVersion)\nfile=\(fileName)\nsha256=\(normalizedSHA)\nsize=\(size)\n"
        return Data(payload.utf8)
    }

    static func verify(
        envelopeData: Data,
        expectedVersion: String,
        expectedFileName: String,
        actualSHA256: String,
        actualSize: Int64,
        publicKeys: [String: String] = pinnedPublicKeys
    ) throws -> Envelope {
        guard Int64(envelopeData.count) <= maxEnvelopeBytes else {
            throw VerificationError.invalidEnvelope
        }
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: envelopeData)
        } catch {
            throw VerificationError.invalidEnvelope
        }

        guard envelope.format == format else {
            throw VerificationError.unsupportedFormat(envelope.format)
        }
        guard let pubKeyBase64 = publicKeys[envelope.keyId] else {
            throw VerificationError.unknownKeyID(envelope.keyId)
        }
        guard let pubKeyBytes = Data(base64Encoded: pubKeyBase64),
              pubKeyBytes.count == 32,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubKeyBytes) else {
            throw VerificationError.invalidPublicKey
        }

        let normalizedExpectedVersion = expectedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        let normalizedEnvelopeVersion = envelope.version.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        guard normalizedEnvelopeVersion == normalizedExpectedVersion else {
            throw VerificationError.versionMismatch(expected: normalizedExpectedVersion, got: normalizedEnvelopeVersion)
        }
        guard envelope.file == expectedFileName else {
            throw VerificationError.fileMismatch(expected: expectedFileName, got: envelope.file)
        }
        let normalizedActualSHA = actualSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard envelope.sha256.lowercased() == normalizedActualSHA else {
            throw VerificationError.sha256Mismatch
        }
        guard envelope.size == actualSize else {
            throw VerificationError.sizeMismatch(expected: actualSize, got: envelope.size)
        }

        guard let signatureBytes = Data(base64Encoded: envelope.signature),
              signatureBytes.count == 64 else {
            throw VerificationError.invalidSignatureEncoding
        }

        let message = canonicalMessage(
            version: normalizedExpectedVersion,
            fileName: expectedFileName,
            sha256Hex: normalizedActualSHA,
            size: actualSize
        )
        guard publicKey.isValidSignature(signatureBytes, for: message) else {
            throw VerificationError.signatureMismatch
        }

        return envelope
    }
}
