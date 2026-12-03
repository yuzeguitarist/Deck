// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Per-install shared-token auth for the Orbit CLI bridge.

import Foundation
import Security

enum OrbitBridgeAuth {
    static let tokenHeader = "x-orbit-token"
    private static let legacyToken = "orbit-bridge-v1-3c2b9f1a7e0d4a6c8b5e9d2f1a6c7b8e"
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

        #if DEBUG
        if provided == legacyToken {
            return true
        }
        #endif

        return provided == sharedToken
    }

    private static func loadTokenFromDisk() -> String? {
        do {
            let url = tokenFileURL
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let data = try Data(contentsOf: url)
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    private static func saveTokenToDisk(_ token: String) {
        do {
            let dir = tokenFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = tokenFileURL
            try token.data(using: .utf8)?.write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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
