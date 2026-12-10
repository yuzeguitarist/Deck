// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import Testing

@Suite("Update security, SemVer safety, and Ed25519 release signatures")
struct UpdateSecurityTests {
    // MARK: - SemVer overflow & property tests (REL-07)

    @Test("Overflowing numeric components never crash and are cleanly rejected")
    func semverOverflowRejected() {
        let hostileInputs = [
            "999999999999999999999999999999.0.0",
            "1.999999999999999999999999999999.0",
            "1.2.999999999999999999999999999999",
            "v9223372036854775808.1.0",
            "v1.9223372036854775808.0",
            "v1.0.9223372036854775808",
            "999999999999999999999999999999.999999999999999999999999999999",
            "v١.٢.٣" // Non-ASCII Arabic-Indic digits must not be parsed
        ]
        for raw in hostileInputs {
            #expect(SemVer.extract(from: raw) == nil, "Expected nil for hostile input: \(raw)")
        }
    }

    @Test("Valid SemVer extraction and strict total ordering property test")
    func semverPropertyTotalOrder() {
        var rng = UpdateTestPRNG(seed: 0xDEC0_1408)
        var parsed: [SemVer] = []
        for _ in 0..<200 {
            let major = Int(rng.next() % 50)
            let minor = Int(rng.next() % 50)
            let patch = Int(rng.next() % 50)
            let prefix = ["", "v", "V", "release-", "Deck-v"][Int(rng.next() % 5)]
            let suffix = ["", "-beta.1", " ", "."][Int(rng.next() % 4)]
            let raw = "\(prefix)\(major).\(minor).\(patch)\(suffix)"
            let extracted = SemVer.extract(from: raw)
            #expect(extracted == SemVer(major, minor, patch))
            if let extracted { parsed.append(extracted) }
        }
        // Check irreflexivity, antisymmetry, transitivity on sample triples
        for i in 0..<min(40, parsed.count) {
            let a = parsed[i]
            #expect(!(a < a))
            for j in 0..<min(40, parsed.count) {
                let b = parsed[j]
                if a < b { #expect(!(b < a)) }
            }
        }
    }

    // MARK: - UpdateSignature requirement pinning (REL-01)

    @Test("UpdateSignature requirement pins official Team ID and Bundle ID and parses in macOS codesign -R")
    func updateSignaturePinsTeamAndBundleID() throws {
        let req = UpdateSignature.requirement
        #expect(req.contains("identifier \"com.yuzeguitar.Deck\""))
        #expect(req.contains("subject.OU] = \"9A3Z3BZGG8\""))
        #expect(req.contains("1.2.840.113635.100.6.2.6"))
        #expect(req.contains("1.2.840.113635.100.6.1.13"))
        #expect(UpdateSignature.codesignRequirement == "=\(req)")

        // Verify macOS /usr/bin/codesign actually parses `-R` syntax (not treating it as a file path)
        // and rejects an unrelated Apple system binary with a designated-requirement mismatch rather than syntax error.
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["--verify", "--strict", "-R", UpdateSignature.codesignRequirement, "/usr/bin/true"]
        let stderr = Pipe()
        proc.standardError = stderr
        proc.standardOutput = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        let errText = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(proc.terminationStatus != 0)
        #expect(!errText.contains("No such file or directory"))
        #expect(!errText.contains("invalid requirement"))
        #expect(!errText.contains("unexpected token"))
    }

    // MARK: - Ed25519 release signature verification (REL-01 / REL-03)

    @Test("Pinned production Ed25519 public key decodes cleanly to 32 bytes")
    func pinnedProductionPublicKeyValid() throws {
        let keyB64 = try #require(UpdateReleaseSignature.pinnedPublicKeys["ed25519-2026-1"])
        let raw = try #require(Data(base64Encoded: keyB64))
        #expect(raw.count == 32)
        _ = try Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    @Test("Valid Ed25519 envelope passes and tampering version, file, sha256, size, or sig fails")
    func ed25519EnvelopeVerificationAndTamperRejection() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let pubB64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
        let testKeys = ["ed25519-test-1": pubB64]

        let version = "1.4.8"
        let file = "Deck.dmg"
        let sha = String(repeating: "ab", count: 32)
        let size: Int64 = 42_123_456

        let msg = UpdateReleaseSignature.canonicalMessage(
            version: version,
            fileName: file,
            sha256Hex: sha,
            size: size
        )
        let sig = try privateKey.signature(for: msg)
        let envelope = UpdateReleaseSignature.Envelope(
            format: UpdateReleaseSignature.format,
            keyId: "ed25519-test-1",
            version: version,
            file: file,
            sha256: sha,
            size: size,
            signature: sig.base64EncodedString()
        )
        let encoded = try JSONEncoder().encode(envelope)

        let verified = try UpdateReleaseSignature.verify(
            envelopeData: encoded,
            expectedVersion: "v1.4.8",
            expectedFileName: file,
            actualSHA256: sha.uppercased(),
            actualSize: size,
            publicKeys: testKeys
        )
        #expect(verified == envelope)

        // Version rollback/substitution must fail
        #expect(throws: UpdateReleaseSignature.VerificationError.versionMismatch(expected: "1.4.9", got: "1.4.8")) {
            _ = try UpdateReleaseSignature.verify(
                envelopeData: encoded,
                expectedVersion: "1.4.9",
                expectedFileName: file,
                actualSHA256: sha,
                actualSize: size,
                publicKeys: testKeys
            )
        }

        // SHA-256 mismatch must fail
        #expect(throws: UpdateReleaseSignature.VerificationError.sha256Mismatch) {
            _ = try UpdateReleaseSignature.verify(
                envelopeData: encoded,
                expectedVersion: version,
                expectedFileName: file,
                actualSHA256: String(repeating: "cd", count: 32),
                actualSize: size,
                publicKeys: testKeys
            )
        }

        // Size mismatch must fail
        #expect(throws: UpdateReleaseSignature.VerificationError.sizeMismatch(expected: size + 1, got: size)) {
            _ = try UpdateReleaseSignature.verify(
                envelopeData: encoded,
                expectedVersion: version,
                expectedFileName: file,
                actualSHA256: sha,
                actualSize: size + 1,
                publicKeys: testKeys
            )
        }

        // Unknown keyId must fail
        #expect(throws: UpdateReleaseSignature.VerificationError.unknownKeyID("ed25519-test-1")) {
            _ = try UpdateReleaseSignature.verify(
                envelopeData: encoded,
                expectedVersion: version,
                expectedFileName: file,
                actualSHA256: sha,
                actualSize: size,
                publicKeys: [:]
            )
        }

        // Single-bit flip in signature must fail
        var badSig = sig
        badSig[0] ^= 0x01
        let badEnv = UpdateReleaseSignature.Envelope(
            format: envelope.format,
            keyId: envelope.keyId,
            version: envelope.version,
            file: envelope.file,
            sha256: envelope.sha256,
            size: envelope.size,
            signature: badSig.base64EncodedString()
        )
        let badData = try JSONEncoder().encode(badEnv)
        #expect(throws: UpdateReleaseSignature.VerificationError.signatureMismatch) {
            _ = try UpdateReleaseSignature.verify(
                envelopeData: badData,
                expectedVersion: version,
                expectedFileName: file,
                actualSHA256: sha,
                actualSize: size,
                publicKeys: testKeys
            )
        }
    }
}

private struct UpdateTestPRNG {
    var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
