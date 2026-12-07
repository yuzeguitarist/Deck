// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Token management and signature verification for DeckClip UDS protocol.
// Follows the same pattern as OrbitBridgeAuth but with HMAC session signing.

import Foundation
import CommonCrypto

nonisolated enum DeckClipAuth {

    private static let tokenFileName = "deckclip_token"
    private static let localeFileName = "deckclip_locale"
    private static let tokenDirectoryName = "Deck"

    /// Lazily generated/loaded token, locked on first access.
    private static let sharedToken: String = {
        if let token = loadTokenFromDisk(), !token.isEmpty {
            return token
        }
        let token = generateToken()
        saveTokenToDisk(token)
        return token
    }()

    /// Pre-warm the token so the first CLI connection doesn't race.
    static func ensureTokenReady() {
        _ = sharedToken
    }

    // MARK: - Auth

    /// Canonical JSON used for HMAC signing material — mirrors Rust `deckclip_core::auth::canonical_json`.
    /// See `DeckTests/Unit/CLI/Fixtures/canonical_json_vectors.json` / `deckclip-protocol/tests/fixtures/canonical_json_vectors.json`.
    internal static func canonicalJSONForSigning(from value: Any) -> String? {
        canonicalJSONString(from: value)
    }

    /// Validate a token presented by the CLI during handshake.
    static func authorize(token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed == sharedToken
    }

    /// Generate a random session token (32 bytes, hex-encoded).
    static func generateSessionToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        return UUID().uuidString
    }

    // MARK: - HMAC Signature Verification

    /// Verify HMAC-SHA256 signature for a request.
    ///
    /// Signing material: `{timestamp}|{nonce}|{cmd}|{canonical_json(args)}`
    static func verifySignature(
        sig: String,
        timestamp: UInt64,
        nonce: String,
        cmd: String,
        args: Any?,
        sessionKey: String
    ) -> Bool {
        guard let argsJSON = canonicalJSONString(from: args ?? [:]),
              let material = "\(timestamp)|\(nonce)|\(cmd)|\(argsJSON)".data(using: .utf8),
              let keyData = sessionKey.data(using: .utf8) else { return false }

        var hmac = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        keyData.withUnsafeBytes { keyBuf in
            material.withUnsafeBytes { dataBuf in
                CCHmac(
                    CCHmacAlgorithm(kCCHmacAlgSHA256),
                    keyBuf.baseAddress, keyData.count,
                    dataBuf.baseAddress, material.count,
                    &hmac
                )
            }
        }

        let expected = hmac.map { String(format: "%02x", $0) }.joined()
        // Constant-time comparison
        guard sig.count == expected.count else { return false }
        var result: UInt8 = 0
        for (a, b) in zip(sig.utf8, expected.utf8) {
            result |= a ^ b
        }
        return result == 0
    }

    private static func canonicalJSONString(from value: Any) -> String? {
        if value is NSNull {
            return "null"
        }

        if let string = value as? String {
            return quotedJSONString(string)
        }

        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return canonicalJSONNumber(number)
        }

        if let array = value as? [Any] {
            var parts: [String] = []
            parts.reserveCapacity(array.count)
            for item in array {
                guard let encoded = canonicalJSONString(from: item) else { return nil }
                parts.append(encoded)
            }
            return "[" + parts.joined(separator: ",") + "]"
        }

        if let dictionary = value as? [String: Any] {
            let keys = dictionary.keys.sorted()
            var parts: [String] = []
            parts.reserveCapacity(keys.count)
            for key in keys {
                guard let encodedValue = canonicalJSONString(from: dictionary[key] ?? NSNull()) else { return nil }
                parts.append("\(quotedJSONString(key)):\(encodedValue)")
            }
            return "{" + parts.joined(separator: ",") + "}"
        }

        return nil
    }

    private static func canonicalJSONNumber(_ number: NSNumber) -> String? {
        if CFNumberIsFloatType(number) {
            let value = number.doubleValue
            guard value.isFinite else { return nil }
            if value.rounded(.towardZero) == value,
               value >= Double(Int64.min),
               value <= Double(Int64.max) {
                return String(Int64(value))
            }
        }
        return number.stringValue
    }

    private static func quotedJSONString(_ string: String) -> String {
        var output = "\""
        output.reserveCapacity(string.count + 2)
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x22:
                output += "\\\""
            case 0x5C:
                output += "\\\\"
            case 0x08:
                output += "\\b"
            case 0x0C:
                output += "\\f"
            case 0x0A:
                output += "\\n"
            case 0x0D:
                output += "\\r"
            case 0x09:
                output += "\\t"
            case 0x00...0x1F:
                output += String(format: "\\u%04x", scalar.value)
            default:
                output.unicodeScalars.append(scalar)
            }
        }
        output += "\""
        return output
    }

    // MARK: - Token File I/O

    static var tokenFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent(tokenDirectoryName, isDirectory: true)
            .appendingPathComponent(tokenFileName, isDirectory: false)
    }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return Data(bytes).base64EncodedString()
        }
        return UUID().uuidString
    }

    private static func loadTokenFromDisk() -> String? {
        let url = tokenFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func saveTokenToDisk(_ token: String) {
        do {
            let dir = tokenFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = tokenFileURL
            try token.data(using: .utf8)?.write(to: url, options: [.atomic])
            // 0600 = owner read/write only
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
        } catch {
            log.error("DeckClipAuth: failed to save token: \(error)")
        }
    }

    // MARK: - Locale File

    /// Write the app's current effective locale to disk so deckclip CLI can read it.
    /// Uses `Bundle.main.preferredLocalizations` as the source of truth (respects
    /// per-app language overrides and system language settings).
    static func writeLocaleFile() {
        let locale = resolveEffectiveLocale()
        let url = tokenFileURL
            .deletingLastPathComponent()
            .appendingPathComponent(localeFileName, isDirectory: false)
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try locale.data(using: .utf8)?.write(to: url, options: [.atomic])
        } catch {
            log.error("DeckClipAuth: failed to write locale file: \(error)")
        }
    }

    /// Resolve the effective locale the app is currently using.
    private static func resolveEffectiveLocale() -> String {
        let candidates = Bundle.main.preferredLocalizations
        for candidate in candidates {
            let lower = candidate.lowercased()
            if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh_hant") { return "zh-Hant" }
            if lower.hasPrefix("zh-hans") || lower.hasPrefix("zh_hans") || lower == "zh" { return "zh-Hans" }
            if lower.hasPrefix("en") { return "en" }
            if lower.hasPrefix("de") { return "de" }
            if lower.hasPrefix("fr") { return "fr" }
            if lower.hasPrefix("ja") { return "ja" }
            if lower.hasPrefix("ko") { return "ko" }
        }
        return "zh-Hans"
    }
}
