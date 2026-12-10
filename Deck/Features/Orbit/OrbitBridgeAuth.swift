// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Per-install shared-token auth for the Orbit CLI bridge.

import Foundation

enum OrbitBridgeAuth {
    static let tokenHeader = "x-orbit-token"
    private static let tokenFileName = "orbit_bridge_token"
    private static let tokenDirectoryName = "Deck"

    private static let sharedToken: String = {
        if let token = loadTokenFromDisk(), !token.isEmpty {
            return token
        }
        let token = generateToken()
        saveTokenToDisk(token)
        return token
    }()

    static var tokenFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent(tokenDirectoryName, isDirectory: true)
            .appendingPathComponent(tokenFileName, isDirectory: false)
    }

    static func ensureTokenReady() {
        _ = sharedToken
    }

    static func authorize(headers: [String: String]) -> Bool {
        guard let provided = headers[tokenHeader]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !provided.isEmpty else {
            return false
        }
        return constantTimeEqual(Array(provided.utf8), Array(sharedToken.utf8))
    }

    private static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<lhs.count {
            diff |= lhs[i] ^ rhs[i]
        }
        return diff == 0
    }

    private static func loadTokenFromDisk() -> String? {
        do {
            let url = tokenFileURL
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            // Tighten permissions on pre-1.4.8 token files created with default umask (CLI-01).
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let data = try Data(contentsOf: url)
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    /// Writes the bridge token with mode 0600 from creation via atomic temp+rename (CLI-01).
    private static func saveTokenToDisk(_ token: String) {
        do {
            let dir = tokenFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = tokenFileURL
            let tmp = dir.appendingPathComponent(".\(tokenFileName).tmp.\(UUID().uuidString)")
            let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return }
            var closed = false
            defer {
                if !closed { Darwin.close(fd) }
            }
            let bytes = Data(token.utf8)
            var failed = false
            bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        failed = true
                        return
                    }
                    written += n
                }
            }
            Darwin.close(fd)
            closed = true
            guard !failed, Darwin.rename(tmp.path, url.path) == 0 else {
                try? FileManager.default.removeItem(at: tmp)
                return
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // If we cannot persist, keep the in-memory token for this run.
        }
    }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return Data(bytes).base64EncodedString()
        }
        return UUID().uuidString
    }
}
