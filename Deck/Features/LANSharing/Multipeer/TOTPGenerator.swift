// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import CryptoKit

final class TOTPGenerator {
    private let secret: Data
    private let period: TimeInterval = 20  // Valid for 20 seconds

    init() {
        self.secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    init(secret: Data) {
        self.secret = secret
    }

    var currentCode: String {
        let counter = UInt64(Date().timeIntervalSince1970 / period)
        return generateCode(counter: counter)
    }

    var secretBase64: String {
        secret.base64EncodedString()
    }

    func verify(_ code: String) -> Bool {
        let counter = UInt64(Date().timeIntervalSince1970 / period)
        // Allow ±1 time step to tolerate small clock skew between devices.
        if code == generateCode(counter: counter) { return true }
        if counter > 0, code == generateCode(counter: counter - 1) { return true }
        return code == generateCode(counter: counter + 1)
    }

    private func generateCode(counter: UInt64) -> String {
        var counter = counter.bigEndian
        let counterData = withUnsafeBytes(of: &counter) { Data($0) }
        let key = SymmetricKey(data: secret)
        let hmac = HMAC<SHA256>.authenticationCode(for: counterData, using: key)
        let hmacData = Data(hmac)

        // Dynamic truncation
        guard let lastByte = hmacData.last else { return "000000" }
        let offset = Int(lastByte & 0x0f)
        guard offset + 4 <= hmacData.count else { return "000000" }
        let truncated = hmacData.subdata(in: offset..<(offset + 4))
        let bytes = [UInt8](truncated)
        guard bytes.count == 4 else { return "000000" }
        var number = (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
        number &= 0x7fffffff
        number %= 1_000_000

        return String(format: "%06d", number)
    }
}
