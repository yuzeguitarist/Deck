// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// The name under which a device is found on the network. Devices that share a secret recognize each
/// other by it. Everybody else sees random letters that change every day and say neither who it is
/// nor which device.
struct NearbyName: Equatable {
    let group: String
    let device: String

    static let deviceLength = 12
    private static let groupLength = 16

    init(key: VaultKey, day: Int, device: String = NearbyName.randomDevice()) {
        group = String(Self.code("day \(day)", key).hex.prefix(Self.groupLength))
        self.device = device
    }

    init?(_ text: String) {
        let parts = text.split(separator: "-")
        guard parts.count == 2, parts[0].count == Self.groupLength, parts[1].count == Self.deviceLength else { return nil }
        group = String(parts[0])
        device = String(parts[1])
    }

    var text: String { group + "-" + device }

    static func randomDevice() -> String {
        String(SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }.hex.prefix(deviceLength))
    }

    static func day(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 86_400) }

    /// The clocks of two devices can be on both sides of midnight.
    static func groups(of key: VaultKey, around date: Date) -> Set<String> {
        Set((-1...1).map { NearbyName(key: key, day: day(date) + $0, device: "").group })
    }

    fileprivate static func code(_ text: String, _ key: VaultKey) -> Data {
        Data(HMAC<SHA384>.authenticationCode(for: Data(text.utf8), using: key.announcements))
    }
}

/// The names of this device on one day: one for each secret, with the same random part.
struct NearbyNames {
    let day: Int
    let device = NearbyName.randomDevice()

    init(_ date: Date) { day = NearbyName.day(date) }

    func name(for key: VaultKey) -> NearbyName { NearbyName(key: key, day: day, device: device) }

    struct Call: Equatable {
        let other: NearbyName
        let key: VaultKey
        /// Names the other device. A call with a code is apart from the other one, so that neither keeps the
        /// other from being made.
        let id: String
    }

    /// Whom to call. A device has one name for each of its secrets, and is called with the best one. Of two
    /// devices only the one with the smaller name calls. Who shows a code is always called.
    func calls(_ others: [NearbyName], _ plan: FinderPlan, now: Date = Date()) -> [Call] {
        func names(for key: VaultKey) -> [NearbyName] {
            let groups = NearbyName.groups(of: key, around: now)
            return others.filter { $0.device != device && groups.contains($0.group) }
        }
        var calls: [String: Call] = [:]
        for key in plan.keys {
            for other in names(for: key) where device < other.device && calls[other.device] == nil {
                calls[other.device] = Call(other: other, key: key, id: other.device)
            }
        }
        if let scanned = plan.scanned {
            for other in names(for: scanned) { calls["code \(other.device)"] = Call(other: other, key: scanned, id: "code \(other.device)") }
        }
        return Array(calls.values)
    }
}

/// What a device shows over Bluetooth: ids that are as random as the names on the network. With
/// fixed ones everybody could see who uses Deck.
struct BluetoothIDs: Hashable, Sendable {
    let service: UUID
    /// A characteristic with the number of the L2CAP channel and the name of the device.
    let card: UUID
    /// A characteristic that tells the others when there is something for them.
    let bell: UUID

    init(key: VaultKey, day: Int) {
        func id(_ name: String) -> UUID {
            var bytes = Array(NearbyName.code("bluetooth \(name) \(day)", key).prefix(16))
            // The marks of a random UUID.
            bytes[6] = bytes[6] & 0x0F | 0x40
            bytes[8] = bytes[8] & 0x3F | 0x80
            return UUID(uuid: bytes.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
        }
        (service, card, bell) = (id("service"), id("card"), id("bell"))
    }
}
