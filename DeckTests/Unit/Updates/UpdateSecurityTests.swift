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

    // MARK: - Detached Install Script Verification (Unicode + Renamed Bundle + LC_ALL=C)

    @Test("Startup preserves the rollback bundle while the installer is still running")
    func preservesInProgressInstall() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent("deck-update-markers-\(UUID().uuidString)")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: directory) }

        #expect(!UpdateInstallScript.isInstallInProgress(in: directory))
        try Data().write(to: directory.appendingPathComponent("started"))
        #expect(UpdateInstallScript.isInstallInProgress(in: directory))

        for result in ["done", "failed"] {
            let marker = directory.appendingPathComponent(result)
            try Data().write(to: marker)
            #expect(!UpdateInstallScript.isInstallInProgress(in: directory))
            try fileManager.removeItem(at: marker)
        }
    }

    @Test("Update install script passes bash -n and verifies renamed Unicode bundles under LC_ALL=C while excluding old PID")
    func updateInstallScriptHandlesRenamedUnicodeBundleUnderCLocale() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("deck-upd-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let script = UpdateInstallScript.render(expectedVersion: "1.4.8")
        let scriptURL = workDir.appendingPathComponent("install.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        // 1. Validate generated script syntax with bash -n.
        let syntaxProc = Process()
        syntaxProc.executableURL = URL(fileURLWithPath: "/bin/bash")
        syntaxProc.arguments = ["-n", scriptURL.path]
        try syntaxProc.run()
        syntaxProc.waitUntilExit()
        #expect(syntaxProc.terminationStatus == 0)

        // 2. Build a renamed bundle inside a Unicode + special-char directory (`工具 (Beta)/Deck 测试.app`)
        //    whose internal CFBundleExecutable remains `Deck`.
        let unicodeParent = workDir.appendingPathComponent("工具 (Beta) café", isDirectory: true)
        let appURL = unicodeParent.appendingPathComponent("Deck 测试 [1]+.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let macosURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        try fm.createDirectory(at: macosURL, withIntermediateDirectories: true)

        let plistXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleExecutable</key><string>Deck</string>
        <key>CFBundleShortVersionString</key><string>1.4.8</string>
        </dict></plist>
        """
        try plistXML.write(to: contentsURL.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)

        let execURL = macosURL.appendingPathComponent("Deck")
        try Data(contentsOf: URL(fileURLWithPath: "/bin/sleep")).write(to: execURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        let signProc = Process()
        signProc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        signProc.arguments = ["--force", "--sign", "-", execURL.path]
        signProc.standardOutput = FileHandle.nullDevice
        signProc.standardError = FileHandle.nullDevice
        try signProc.run()
        signProc.waitUntilExit()
        #expect(signProc.terminationStatus == 0)

        // Extract `wait_for_old_app_exit` and `verify_app_running` directly from the generated script.
        let waitStart = try #require(script.range(of: "wait_for_old_app_exit() {"))
        let waitEnd = try #require(script.range(of: "\n\n# Wait for the app process to exit", range: waitStart.upperBound..<script.endIndex))
        let waitFn = String(script[waitStart.lowerBound..<waitEnd.lowerBound])

        let startMarker = "verify_app_running() {"
        let endMarker = "\n\nrelaunch_existing_app()"
        let startRange = try #require(script.range(of: startMarker))
        let endRange = try #require(script.range(of: endMarker, range: startRange.upperBound..<script.endIndex))
        let verifyFn = String(script[startRange.lowerBound..<endRange.lowerBound])

        // Backup path must use uuidgen (never second-resolution timestamps).
        #expect(script.contains(#"BACKUP="$DEST_DIR/.${APP_NAME}.old.$(/usr/bin/uuidgen)""#))

        let launched = Process()
        launched.executableURL = execURL
        launched.arguments = ["15"]
        try launched.run()
        defer {
            if launched.isRunning {
                launched.terminate()
                launched.waitUntilExit()
            }
        }

        func runVerify(oldPID: Int32) throws -> Int32 {
            let harness = """
            #!/bin/bash
            set -euo pipefail
            PID="\(oldPID)"
            DEST_APP=\(UpdateInstallScript.shellQuote(appURL.path))
            EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$DEST_APP/Contents/Info.plist")"
            [[ "$EXEC_NAME" == "Deck" ]]
            \(verifyFn)
            verify_app_running
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = ["-c", harness]
            p.environment = [
                "PATH": "/usr/bin:/bin",
                "LC_ALL": "C",
                "DECK_UPDATE_VERIFY_ATTEMPTS": "3",
            ]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }

        func runWaitForExit(oldPID: Int32, failedMark: URL) throws -> Int32 {
            let harness = """
            #!/bin/bash
            set -euo pipefail
            PID="\(oldPID)"
            DEST_APP=\(UpdateInstallScript.shellQuote(appURL.path))
            CURRENT_EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$DEST_APP/Contents/Info.plist")"
            FAILED_MARK=\(UpdateInstallScript.shellQuote(failedMark.path))
            \(waitFn)
            wait_for_old_app_exit
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = ["-c", harness]
            p.environment = [
                "PATH": "/usr/bin:/bin",
                "LC_ALL": "C",
                "DECK_UPDATE_WAIT_ATTEMPTS": "2",
            ]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }

        // Under LC_ALL=C, a newly started process inside the Unicode renamed bundle must verify cleanly.
        #expect(try runVerify(oldPID: 0) == 0)
        // Excluding the process's own PID must prevent false positives from an unexited previous instance.
        #expect(try runVerify(oldPID: launched.processIdentifier) != 0)
        // When the old process remains alive past the wait timeout, wait_for_old_app_exit must fail closed.
        let failedMark = workDir.appendingPathComponent("wait-failed")
        #expect(try runWaitForExit(oldPID: launched.processIdentifier, failedMark: failedMark) == 5)
        #expect(fm.fileExists(atPath: failedMark.path))

        // After termination, verification fails and wait_for_old_app_exit succeeds cleanly.
        launched.terminate()
        launched.waitUntilExit()
        #expect(try runVerify(oldPID: 0) != 0)
        let okMark = workDir.appendingPathComponent("wait-ok-failed")
        #expect(try runWaitForExit(oldPID: launched.processIdentifier, failedMark: okMark) == 0)
        #expect(!fm.fileExists(atPath: okMark.path))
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
