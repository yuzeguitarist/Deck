// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// The name under which a device is found on the network. Devices of the same person
/// recognize each other by it. Everybody else sees random letters that change every day and
/// say neither who it is nor which device.
struct NearbyName: Equatable {
    let group: String
    let device: String

    static let deviceLength = 12
    private static let groupLength = 16

    init(key: VaultKey, day: Int) {
        let code = HMAC<SHA256>.authenticationCode(for: Data("day \(day)".utf8), using: key.derive(.nearby))
        group = String(Data(code).hex.prefix(Self.groupLength))
        device = String(SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }.hex.prefix(Self.deviceLength))
    }

    init?(_ text: String) {
        let parts = text.split(separator: "-")
        guard parts.count == 2, parts[0].count == Self.groupLength, parts[1].count == Self.deviceLength else { return nil }
        group = String(parts[0])
        device = String(parts[1])
    }

    var text: String { group + "-" + device }

    static func day(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 86_400) }

    /// The clocks of two devices can be on both sides of midnight.
    static func groups(of key: VaultKey, around date: Date) -> Set<String> {
        Set((-1...1).map { NearbyName(key: key, day: day(date) + $0).group })
    }
}
