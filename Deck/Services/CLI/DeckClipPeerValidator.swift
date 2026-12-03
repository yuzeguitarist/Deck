// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Validates that a connecting process is the official deckclip binary
// by comparing its SHA-256 hash against the binary bundled in the App.

import Foundation
import CommonCrypto
import Darwin

/// Maximum path size for proc_pidpath (4 * MAXPATHLEN = 4096).
nonisolated private let PROC_PIDPATHINFO_MAXSIZE: Int32 = 4 * 1024

nonisolated final class DeckClipPeerValidator: @unchecked Sendable {
    static let shared = DeckClipPeerValidator()

    /// SHA-256 hex hash of the bundled deckclip binary. nil if not found.
    private let hashLock = NSLock()
    private var knownHash: String?

    private init() {}

    /// Call once at app launch to compute the hash of the bundled binary.
    func initialize() {
        guard let path = bundledBinaryPath() else {
            log.info("DeckClipPeerValidator: no bundled deckclip binary (dev mode)")
            return
        }
        let hash = sha256Hex(ofFileAt: path)
        hashLock.lock()
        knownHash = hash
        hashLock.unlock()
        if let h = hash {
            log.info("DeckClipPeerValidator: known hash = \(h.prefix(16))…")
        }
    }

    /// Validate the peer process identified by `pid`.
    ///
    /// Returns `true` if:
    /// - No binary is bundled (dev/debug mode — skip validation)
    /// - The peer binary resolves into the App Bundle and its hash matches
    func validate(pid: pid_t) -> Bool {
        // Dev mode: no bundled binary → allow all
        hashLock.lock()
        let expectedHash = knownHash
        hashLock.unlock()
        guard let expectedHash else { return true }

        guard let peerPath = pathForPid(pid) else { return false }

        // Resolve symlinks (e.g. /usr/local/bin/deckclip → Deck.app/Contents/Resources/deckclip)
        let resolved = (peerPath as NSString).resolvingSymlinksInPath

        // Must resolve into this App Bundle
        let bundleDir = Bundle.main.bundlePath
        guard resolved.hasPrefix(bundleDir) else {
            log.error("DeckClipPeerValidator: peer path \(resolved) not in App Bundle")
            return false
        }

        guard let peerHash = sha256Hex(ofFileAt: resolved) else { return false }
        return peerHash == expectedHash
    }

    // MARK: - Helpers

    /// Path of the deckclip binary inside the App Bundle.
    private func bundledBinaryPath() -> String? {
        // Check Resources/ first (standard location)
        if let p = Bundle.main.path(forResource: "deckclip", ofType: nil) {
            return p
        }
        // Fallback: MacOS/
        let macos = Bundle.main.bundlePath + "/Contents/MacOS/deckclip"
        if FileManager.default.fileExists(atPath: macos) {
            return macos
        }
        return nil
    }

    /// Get the binary path of a process by PID using proc_pidpath.
    private func pathForPid(_ pid: pid_t) -> String? {
        let bufSize = Int(PROC_PIDPATHINFO_MAXSIZE)
        var buf = [CChar](repeating: 0, count: bufSize)
        let result = proc_pidpath(pid, &buf, UInt32(bufSize))
        guard result > 0 else { return nil }
        return String(
            decoding: buf.prefix(Int(result)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )
    }

    /// SHA-256 hex digest of a file.
    private func sha256Hex(ofFileAt path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { buf in
            _ = CC_SHA256(buf.baseAddress, CC_LONG(data.count), &hash)
        }
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}
