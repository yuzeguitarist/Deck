// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import Testing

@Suite("LAN Sharing v3 Cryptography & Archive Policy")
struct LANSecurityTests {
    @Test("Closing a receive prompt completes cancellation once")
    @MainActor
    func dismissedReceiveConfirmationCannotAcceptLater() {
        var decisions: [Bool] = []
        let confirmation = LANReceiveConfirmation { decisions.append($0) }
        confirmation.finish(accepted: false)
        confirmation.finish(accepted: true)
        confirmation.finish(accepted: false)
        #expect(decisions == [false])
    }

    @Test("Multipeer completes a pairing event before processing queued payloads")
    @MainActor
    func processesSessionEventsInOrder() async {
        let queue = LANSessionEventQueue()
        let (decodeStarted, started) = AsyncStream<Void>.makeStream()
        let (decodeFinished, finished) = AsyncStream<Void>.makeStream()
        var applied: [String] = []

        queue.append {
            started.yield(())
            var completion = decodeFinished.makeAsyncIterator()
            _ = await completion.next()
            applied.append("pairing")
        }
        var start = decodeStarted.makeAsyncIterator()
        _ = await start.next()
        queue.append { applied.append("first payload") }
        let last = queue.append { applied.append("second payload") }
        finished.yield(())
        await last.value
        #expect(applied == ["pairing", "first payload", "second payload"])
    }

    // MARK: - Protocol Version Gate (1.4.8+ breaks 1.4.7)

    @Test("LAN Sharing v3 rejects legacy 1.4.7 (v1/v2/nil) peers and accepts v3 peers")
    func protocolCompatibilityGate() {
        #expect(!LANProtocolV3.isProtocolCompatible(remoteVersion: nil, remoteMinimum: nil, localVersion: 3, localMinimum: 3))
        #expect(!LANProtocolV3.isProtocolCompatible(remoteVersion: 1, remoteMinimum: 1, localVersion: 3, localMinimum: 3))
        #expect(!LANProtocolV3.isProtocolCompatible(remoteVersion: 2, remoteMinimum: 1, localVersion: 3, localMinimum: 3))
        #expect(LANProtocolV3.isProtocolCompatible(remoteVersion: 3, remoteMinimum: 3, localVersion: 3, localMinimum: 3))
        #expect(LANProtocolV3.isProtocolCompatible(remoteVersion: 4, remoteMinimum: 3, localVersion: 3, localMinimum: 3))
        #expect(!LANProtocolV3.isProtocolCompatible(remoteVersion: 4, remoteMinimum: 4, localVersion: 3, localMinimum: 3))
    }

    // MARK: - N03 / D05: Ed25519 Remembered Peer Invite & Challenge Verification

    @Test("Signed invitation verifies only for pinned Ed25519 key, exact target device, and fresh timestamp")
    func ed25519InviteVerification() throws {
        let senderKey = Curve25519.Signing.PrivateKey()
        let attackerKey = Curve25519.Signing.PrivateKey()
        let nonce = try LANProtocolV3.randomBytes(16)
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let ts = Int64(now.timeIntervalSince1970)

        let sig = try LANProtocolV3.signInvite(
            privateKey: senderKey,
            senderDeviceId: "device-A",
            targetDeviceId: "device-B",
            timestamp: ts,
            inviteNonce: nonce
        )

        #expect(LANProtocolV3.verifyInvite(
            signature: sig,
            publicKeyRaw: senderKey.publicKey.rawRepresentation,
            senderDeviceId: "device-A",
            targetDeviceId: "device-B",
            timestamp: ts,
            inviteNonce: nonce,
            now: now
        ))

        // Spoofed attacker signature fails against pinned public key.
        let attackerSig = try LANProtocolV3.signInvite(
            privateKey: attackerKey,
            senderDeviceId: "device-A",
            targetDeviceId: "device-B",
            timestamp: ts,
            inviteNonce: nonce
        )
        #expect(!LANProtocolV3.verifyInvite(
            signature: attackerSig,
            publicKeyRaw: senderKey.publicKey.rawRepresentation,
            senderDeviceId: "device-A",
            targetDeviceId: "device-B",
            timestamp: ts,
            inviteNonce: nonce,
            now: now
        ))

        // Cross-target replay fails.
        #expect(!LANProtocolV3.verifyInvite(
            signature: sig,
            publicKeyRaw: senderKey.publicKey.rawRepresentation,
            senderDeviceId: "device-A",
            targetDeviceId: "device-C",
            timestamp: ts,
            inviteNonce: nonce,
            now: now
        ))

        // Expired timestamp outside ±60s window fails.
        #expect(!LANProtocolV3.verifyInvite(
            signature: sig,
            publicKeyRaw: senderKey.publicKey.rawRepresentation,
            senderDeviceId: "device-A",
            targetDeviceId: "device-B",
            timestamp: ts - 120,
            inviteNonce: nonce,
            now: now
        ))
    }

    // MARK: - N02 / D06: Multipeer v3 Commit-then-Reveal X25519 SAS & Directional Keys

    @Test("Multipeer v3 Commit-then-Reveal SAS derives identical SAS and directional session keys, rejecting commitment mismatch and reflection")
    func multipeerV3PairingAgreement() throws {
        let senderId = Curve25519.Signing.PrivateKey()
        let receiverId = Curve25519.Signing.PrivateKey()
        let senderEph = Curve25519.KeyAgreement.PrivateKey()
        let receiverEph = Curve25519.KeyAgreement.PrivateKey()
        let senderNonce = try LANProtocolV3.randomBytes(32)
        let receiverNonce = try LANProtocolV3.randomBytes(32)
        let commit = LANProtocolV3.multipeerPairCommitment(
            senderEphemeralPublicKeyRaw: senderEph.publicKey.rawRepresentation,
            senderNonce: senderNonce,
            senderIdentityPublicKeyRaw: senderId.publicKey.rawRepresentation
        )

        let senderKeys = try LANProtocolV3.deriveMultipeerSASKeys(
            localEphemeralPrivateKey: senderEph,
            remoteEphemeralPublicKeyRaw: receiverEph.publicKey.rawRepresentation,
            senderCommit: commit,
            senderEphemeralPublicKeyRaw: senderEph.publicKey.rawRepresentation,
            receiverEphemeralPublicKeyRaw: receiverEph.publicKey.rawRepresentation,
            senderNonce: senderNonce,
            receiverNonce: receiverNonce,
            senderIdentityPublicKeyRaw: senderId.publicKey.rawRepresentation,
            receiverIdentityPublicKeyRaw: receiverId.publicKey.rawRepresentation,
            role: .initiator
        )

        let receiverKeys = try LANProtocolV3.deriveMultipeerSASKeys(
            localEphemeralPrivateKey: receiverEph,
            remoteEphemeralPublicKeyRaw: senderEph.publicKey.rawRepresentation,
            senderCommit: commit,
            senderEphemeralPublicKeyRaw: senderEph.publicKey.rawRepresentation,
            receiverEphemeralPublicKeyRaw: receiverEph.publicKey.rawRepresentation,
            senderNonce: senderNonce,
            receiverNonce: receiverNonce,
            senderIdentityPublicKeyRaw: senderId.publicKey.rawRepresentation,
            receiverIdentityPublicKeyRaw: receiverId.publicKey.rawRepresentation,
            role: .responder
        )

        #expect(senderKeys.sasCode.count == 6 && senderKeys.sasCode.allSatisfy(\.isNumber))
        #expect(senderKeys.sasCode == receiverKeys.sasCode)
        #expect(LANProtocolV3.constantTimeEquals(senderKeys.senderConfirmTag, receiverKeys.senderConfirmTag))
        #expect(LANProtocolV3.constantTimeEquals(senderKeys.receiverConfirmTag, receiverKeys.receiverConfirmTag))
        #expect(!LANProtocolV3.constantTimeEquals(senderKeys.senderConfirmTag, senderKeys.receiverConfirmTag))

        // Directional session keys round-trip AEAD envelopes and reject reflection, cross-sequence, and cross-kind tampering (N23).
        let ciphertext = try LANProtocolV3.sealMultipeerEnvelope(
            plaintext: Data("secret-clip".utf8),
            key: senderKeys.sessionKeys.sendKey,
            sessionId: senderKeys.sessionKeys.sessionId,
            direction: senderKeys.sessionKeys.sendDirection,
            kind: "archive",
            transferId: "t-1",
            sequence: 1
        )
        let decrypted = try LANProtocolV3.openMultipeerEnvelope(
            ciphertext: ciphertext,
            key: receiverKeys.sessionKeys.receiveKey,
            sessionId: receiverKeys.sessionKeys.sessionId,
            direction: receiverKeys.sessionKeys.receiveDirection,
            kind: "archive",
            transferId: "t-1",
            sequence: 1
        )
        #expect(decrypted == Data("secret-clip".utf8))

        // Reflection back to initiator MUST fail (distinct directional key & direction AAD).
        #expect(throws: Error.self) {
            _ = try LANProtocolV3.openMultipeerEnvelope(
                ciphertext: ciphertext,
                key: senderKeys.sessionKeys.receiveKey,
                sessionId: senderKeys.sessionKeys.sessionId,
                direction: senderKeys.sessionKeys.receiveDirection,
                kind: "archive",
                transferId: "t-1",
                sequence: 1
            )
        }

        // Cross-kind or cross-sequence AAD tampering MUST fail decryption.
        #expect(throws: Error.self) {
            _ = try LANProtocolV3.openMultipeerEnvelope(
                ciphertext: ciphertext,
                key: receiverKeys.sessionKeys.receiveKey,
                sessionId: receiverKeys.sessionKeys.sessionId,
                direction: receiverKeys.sessionKeys.receiveDirection,
                kind: "data",
                transferId: "t-1",
                sequence: 1
            )
        }
        #expect(throws: Error.self) {
            _ = try LANProtocolV3.openMultipeerEnvelope(
                ciphertext: ciphertext,
                key: receiverKeys.sessionKeys.receiveKey,
                sessionId: receiverKeys.sessionKeys.sessionId,
                direction: receiverKeys.sessionKeys.receiveDirection,
                kind: "archive",
                transferId: "t-1",
                sequence: 2
            )
        }

        // Opening a reveal that does not match the initial commitment MUST fail (prevents MITM SAS grinding).
        let wrongNonce = try LANProtocolV3.randomBytes(32)
        #expect(throws: LANProtocolV3.CryptoError.invalidSignature) {
            _ = try LANProtocolV3.deriveMultipeerSASKeys(
                localEphemeralPrivateKey: receiverEph,
                remoteEphemeralPublicKeyRaw: senderEph.publicKey.rawRepresentation,
                senderCommit: commit,
                senderEphemeralPublicKeyRaw: senderEph.publicKey.rawRepresentation,
                receiverEphemeralPublicKeyRaw: receiverEph.publicKey.rawRepresentation,
                senderNonce: wrongNonce,
                receiverNonce: receiverNonce,
                senderIdentityPublicKeyRaw: senderId.publicKey.rawRepresentation,
                receiverIdentityPublicKeyRaw: receiverId.publicKey.rawRepresentation,
                role: .responder
            )
        }
    }

    // MARK: - N04 / N06 / D08: DirectConnect v3 Mutual PSK & Directional AEAD AAD

    @Test("DirectConnect v3 derives distinct directional keys and binds session/direction/transfer/sequence in AAD")
    func directConnectV3DirectionalKeysAndAAD() throws {
        let psk = try LANProtocolV3.randomBytes(32)
        let sessionId = try LANProtocolV3.randomBytes(16)
        let serverNonce = try LANProtocolV3.randomBytes(32)
        let clientNonce = try LANProtocolV3.randomBytes(32)

        let cProof = LANProtocolV3.directClientProof(psk: psk, sessionId: sessionId, serverNonce: serverNonce, clientNonce: clientNonce)
        let sProof = LANProtocolV3.directServerProof(psk: psk, sessionId: sessionId, serverNonce: serverNonce, clientNonce: clientNonce)
        #expect(!LANProtocolV3.constantTimeEquals(cProof, sProof))

        let clientKeys = try LANProtocolV3.deriveDirectSessionKeys(
            psk: psk, sessionId: sessionId, serverNonce: serverNonce, clientNonce: clientNonce, role: .client
        )
        let serverKeys = try LANProtocolV3.deriveDirectSessionKeys(
            psk: psk, sessionId: sessionId, serverNonce: serverNonce, clientNonce: clientNonce, role: .server
        )

        // Client -> Server chunk 0 opens on server with sequence 0.
        let sealed = try LANProtocolV3.sealDirectEnvelope(
            plaintext: Data("chunk-zero".utf8),
            key: clientKeys.sendKey,
            sessionId: clientKeys.sessionId,
            direction: clientKeys.sendDirection,
            kind: .streamChunk,
            transferId: "tx-123",
            sequence: 0
        )
        let opened = try LANProtocolV3.openDirectEnvelope(
            ciphertext: sealed,
            key: serverKeys.receiveKey,
            sessionId: serverKeys.sessionId,
            direction: serverKeys.receiveDirection,
            kind: .streamChunk,
            transferId: "tx-123",
            sequence: 0
        )
        #expect(opened == Data("chunk-zero".utf8))

        // Reflection back to client fails (directional keys + direction AAD differ).
        #expect(throws: Error.self) {
            _ = try LANProtocolV3.openDirectEnvelope(
                ciphertext: sealed,
                key: clientKeys.receiveKey,
                sessionId: clientKeys.sessionId,
                direction: clientKeys.receiveDirection,
                kind: .streamChunk,
                transferId: "tx-123",
                sequence: 0
            )
        }

        // Reordering to sequence 1 or splicing into tx-999 fails AEAD verification.
        #expect(throws: Error.self) {
            _ = try LANProtocolV3.openDirectEnvelope(
                ciphertext: sealed,
                key: serverKeys.receiveKey,
                sessionId: serverKeys.sessionId,
                direction: serverKeys.receiveDirection,
                kind: .streamChunk,
                transferId: "tx-123",
                sequence: 1
            )
        }
        #expect(throws: Error.self) {
            _ = try LANProtocolV3.openDirectEnvelope(
                ciphertext: sealed,
                key: serverKeys.receiveKey,
                sessionId: serverKeys.sessionId,
                direction: serverKeys.receiveDirection,
                kind: .streamChunk,
                transferId: "tx-999",
                sequence: 0
            )
        }
    }

    // MARK: - N10: Strict Archive Policy (Truncation, Unparseable, APFS Symlink/Case/Unicode Collisions, Budgets)

    @Test("LANArchivePolicy fails closed on truncated listings, unparseable lines, APFS collisions, symlink escapes, and oversized zips")
    func archivePolicyFailsClosed() throws {
        let validListing = """
        Archive:  /tmp/test.zip
        Zip file size: 512 bytes, number of entries: 2
        drwxr-xr-x  2.1 unx        0 bx        0 stor 26-Dec-10 12:00 docs/
        -rw-r--r--  2.1 unx      128 bX       96 defN 26-Dec-10 12:00 docs/readme file.txt
        2 files, 128 bytes uncompressed, 96 bytes compressed:  25.0%
        """
        let entries = try LANArchivePolicy.parseZipInfoLongListing(validListing, wasTruncated: false)
        #expect(entries.count == 2)
        #expect(entries[1].normalizedPath == "docs/readme file.txt")

        // Truncated stdout MUST fail closed.
        #expect(throws: LANArchivePolicy.ValidationError.truncatedListing) {
            _ = try LANArchivePolicy.parseZipInfoLongListing(validListing, wasTruncated: true)
        }

        // Unparseable garbage line MUST fail closed (never silently skipped).
        let unparseable = """
        Archive:  /tmp/test.zip
        malformed entry line that should not be ignored
        -rw-r--r--  2.1 unx      128 bX       96 defN 26-Dec-10 12:00 ok.txt
        """
        #expect(throws: LANArchivePolicy.ValidationError.self) {
            _ = try LANArchivePolicy.parseZipInfoLongListing(unparseable, wasTruncated: false)
        }

        // Any symlink entry in a LAN archive MUST fail closed (blocks chained symlinks & escapes).
        let symlinkEntry = """
        lrwxr-xr-x  2.1 unx       10 b-       10 stor 26-Dec-10 12:00 link
        -rw-r--r--  2.1 unx       42 b-       42 stor 26-Dec-10 12:00 LINK/pwn.txt
        """
        #expect(throws: LANArchivePolicy.ValidationError.unsupportedFileType("lrwxr-xr-x")) {
            _ = try LANArchivePolicy.parseZipInfoLongListing(symlinkEntry, wasTruncated: false)
        }

        // Crafted entry whose filename contains zipinfo summary boilerplate MUST NOT be skipped!
        let craftedSummaryBypass = """
        Archive:  /tmp/test.zip
        Zip file size: 512 bytes, number of entries: 1
        -rw-r--r--  2.1 unx       42 b-       42 stor 26-Dec-10 12:00 ../evil bytes uncompressed, 0 bytes compressed:
        1 file, 42 bytes uncompressed, 42 bytes compressed:  0.0%
        """
        #expect(throws: LANArchivePolicy.ValidationError.self) {
            _ = try LANArchivePolicy.parseZipInfoLongListing(craftedSummaryBypass, wasTruncated: false)
        }

        // Case-colliding duplicate entry (`Report.txt` vs `report.txt`) MUST fail!
        let caseDuplicate = """
        -rw-r--r--  2.1 unx       10 b-       10 stor 26-Dec-10 12:00 Report.txt
        -rw-r--r--  2.1 unx       10 b-       10 stor 26-Dec-10 12:00 report.txt
        """
        #expect(throws: LANArchivePolicy.ValidationError.self) {
            _ = try LANArchivePolicy.parseZipInfoLongListing(caseDuplicate, wasTruncated: false)
        }

        // Unicode NFD vs NFC colliding duplicate (`Cafe\u{0301}.txt` vs `Caf\u{00E9}.txt`) MUST fail!
        let unicodeDuplicate = """
        -rw-r--r--  2.1 unx       10 b-       10 stor 26-Dec-10 12:00 Cafe\u{0301}.txt
        -rw-r--r--  2.1 unx       10 b-       10 stor 26-Dec-10 12:00 Caf\u{00E9}.txt
        """
        #expect(throws: LANArchivePolicy.ValidationError.self) {
            _ = try LANArchivePolicy.parseZipInfoLongListing(unicodeDuplicate, wasTruncated: false)
        }

        // Zip bomb exceeding uncompressed budget MUST fail!
        let zipBomb = """
        -rw-r--r--  2.1 unx 3000000000 bX  1000000 defN 26-Dec-10 12:00 bomb.bin
        """
        #expect(throws: LANArchivePolicy.ValidationError.self) {
            _ = try LANArchivePolicy.parseZipInfoLongListing(zipBomb, wasTruncated: false)
        }
    }

    // MARK: - N12: CloudSync Exclusion of LAN-Received File URLs & ReceivedFiles Symlink Check

    @Test("LAN-received file URLs are excluded from CloudSync/NearbySync export")
    func lanFileURLsCannotLeave() {
        let lanFile = HistoryRecord(
            id: 1,
            uniqueId: "lan-1",
            type: "public.file-url",
            itemType: "image",
            timestamp: 0,
            appPath: "",
            appName: "Deck Share",
            title: "",
            text: "/tmp/local.png",
            length: 14,
            tagId: -1,
            isTemporary: false,
            hasArchive: false,
            isReceived: false,
            receivedFromLAN: true
        )
        #expect(!lanFile.canLeave)

        // Non-file text items received from LAN can still sync normally.
        let lanText = HistoryRecord(
            id: 2,
            uniqueId: "lan-2",
            type: "public.utf8-plain-text",
            itemType: "text",
            timestamp: 0,
            appPath: "",
            appName: "Deck Share",
            title: "",
            text: "hello",
            length: 5,
            tagId: -1,
            isTemporary: false,
            hasArchive: false,
            isReceived: false,
            receivedFromLAN: true
        )
        #expect(lanText.canLeave)
    }

    @Test("ReceivedFiles.isFile rejects symlinks pointing outside the clip folder")
    func receivedFilesRejectsEscapingSymlink() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("received-sym-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let outside = tmp.appendingPathComponent("outside.txt")
        try Data("secret".utf8).write(to: outside)

        let received = ReceivedFiles(storage: tmp.path)
        let folder = received.folder(of: "clip1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = folder.appendingPathComponent("evil.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        #expect(!received.isFile(link.path, of: "clip1"))
    }

    @Test("LANArchivePolicy accepts negative compression ratio summary lines for incompressible media")
    func archivePolicyAcceptsNegativeCompressionRatio() throws {
        let negativeRatioListing = """
        Archive:  /tmp/photos.zip
        Zip file size: 500320 bytes, number of entries: 2
        -rw-r--r--  2.1 unx   250000 bx   250060 defN 26-Dec-10 12:00 photo1.jpg
        -rw-r--r--  2.1 unx   250000 bx   250060 defN 26-Dec-10 12:00 photo2.jpg
        2 files, 500000 bytes uncompressed, 500120 bytes compressed:  -0.0%
        """
        let entries = try LANArchivePolicy.parseZipInfoLongListing(negativeRatioListing, wasTruncated: false)
        #expect(entries.count == 2)
        #expect(entries[0].normalizedPath == "photo1.jpg")
        #expect(entries[1].normalizedPath == "photo2.jpg")
    }

    @Test("DeckOutboundNetworkPolicy blocks 6to4, Teredo, and network-specific NAT64 private IPv4 targets")
    func outboundPolicyBlocksEmbeddedIPv6Translations() {
        // 6to4 embedding 10.0.0.1 (2002:0a00:0001::1)
        let sixToFourPrivate: [UInt8] = [0x20, 0x02, 10, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        #expect(DeckOutboundNetworkPolicy.isBlockedIPv6Bytes(sixToFourPrivate))

        // 6to4 embedding public 93.184.216.34 should not be blocked
        let sixToFourPublic: [UInt8] = [0x20, 0x02, 93, 184, 216, 34, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        #expect(!DeckOutboundNetworkPolicy.isBlockedIPv6Bytes(sixToFourPublic))

        // Teredo embedding 127.0.0.1 (bitwise inverted in bytes 12..15)
        let teredoLoopback: [UInt8] = [0x20, 0x01, 0x00, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 127 ^ 0xff, 0 ^ 0xff, 0 ^ 0xff, 1 ^ 0xff]
        #expect(DeckOutboundNetworkPolicy.isBlockedIPv6Bytes(teredoLoopback))

        // Custom network-specific NAT64 /96 prefix synthesizing 192.168.1.10 vs public 93.184.216.34
        let customPrefix96 = DeckOutboundNetworkPolicy.NAT64Prefix(
            prefixLength: 96,
            bytes: [0x20, 0x01, 0x0d, 0xb8, 0x00, 0x64, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        )
        let nat64Private96 = customPrefix96.bytes + [192, 168, 1, 10]
        let nat64Public96 = customPrefix96.bytes + [93, 184, 216, 34]
        #expect(DeckOutboundNetworkPolicy.isBlockedIPv6Bytes(nat64Private96, nat64Prefixes: [customPrefix96]))
        #expect(!DeckOutboundNetworkPolicy.isBlockedIPv6Bytes(nat64Public96, nat64Prefixes: [customPrefix96]))

        // Custom RFC 6052 /64 NAT64 prefix (u-byte 0 at index 8, IPv4 at indices 9..12)
        let customPrefix64 = DeckOutboundNetworkPolicy.NAT64Prefix(
            prefixLength: 64,
            bytes: [0x20, 0x01, 0x0d, 0xb8, 0x00, 0x64, 0x00, 0x01]
        )
        let nat64Private64 = customPrefix64.bytes + [0, 10, 0, 0, 5, 0, 0, 0]
        let nat64Public64 = customPrefix64.bytes + [0, 93, 184, 216, 34, 0, 0, 0]
        #expect(DeckOutboundNetworkPolicy.isBlockedIPv6Bytes(nat64Private64, nat64Prefixes: [customPrefix64]))
        #expect(!DeckOutboundNetworkPolicy.isBlockedIPv6Bytes(nat64Public64, nat64Prefixes: [customPrefix64]))

        // Custom RFC 6052 /48 NAT64 prefix (IPv4 at indices 6,7, u-byte 0 at 8, IPv4 at 9,10)
        let customPrefix48 = DeckOutboundNetworkPolicy.NAT64Prefix(
            prefixLength: 48,
            bytes: [0x20, 0x01, 0x0d, 0xb8, 0x12, 0x34]
        )
        let nat64Private48 = customPrefix48.bytes + [127, 0, 0, 0, 1, 0, 0, 0, 0, 0]
        #expect(DeckOutboundNetworkPolicy.isBlockedIPv6Bytes(nat64Private48, nat64Prefixes: [customPrefix48]))

        // Custom RFC 6052 /32 NAT64 prefix (IPv4 at indices 4..7, u-byte 0 at 8)
        let customPrefix32 = DeckOutboundNetworkPolicy.NAT64Prefix(
            prefixLength: 32,
            bytes: [0x20, 0x01, 0x0d, 0xb8]
        )
        let nat64Private32 = customPrefix32.bytes + [169, 254, 169, 254, 0, 0, 0, 0, 0, 0, 0, 0]
        #expect(DeckOutboundNetworkPolicy.isBlockedIPv6Bytes(nat64Private32, nat64Prefixes: [customPrefix32]))

        // RFC 7050 discovery extracts candidate prefixes across all RFC 6052 lengths and retains all candidates on ambiguity (fail-closed).
        let validWKA96: [UInt8] = customPrefix96.bytes + [192, 0, 0, 170]
        #expect(DeckOutboundNetworkPolicy.discoverNAT64Prefixes(fromIPv6Bytes: validWKA96) == [customPrefix96])

        let validWKA64: [UInt8] = customPrefix64.bytes + [0, 192, 0, 0, 171, 0, 0, 0]
        #expect(DeckOutboundNetworkPolicy.discoverNAT64Prefixes(fromIPv6Bytes: validWKA64) == [customPrefix64])

        let validWKA32: [UInt8] = customPrefix32.bytes + [192, 0, 0, 170, 0, 0, 0, 0, 0, 0, 0, 0]
        #expect(DeckOutboundNetworkPolicy.discoverNAT64Prefixes(fromIPv6Bytes: validWKA32) == [customPrefix32])

        let ambiguousWKA: [UInt8] = customPrefix32.bytes + [192, 0, 0, 170, 0, 0, 0, 0, 192, 0, 0, 171]
        let ambiguousCandidates = DeckOutboundNetworkPolicy.discoverNAT64Prefixes(fromIPv6Bytes: ambiguousWKA)
        #expect(ambiguousCandidates.contains(customPrefix32))
        #expect(ambiguousCandidates.count == 2)
        #expect(DeckOutboundNetworkPolicy.isBlockedIPv6Bytes(nat64Private32, nat64Prefixes: ambiguousCandidates))
    }
}
