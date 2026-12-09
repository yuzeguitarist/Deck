// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation
import IOKit

/// What this Mac keeps for itself: its number and its identity among the person's devices, what it
/// knows of the others, and keys that they gave to it.
///
/// It is in the login keychain, like the other secrets of Deck. Builds without a provisioning profile
/// have no other. A Mac that is set up from this one gets a copy of that keychain, so the items belong
/// to this machine by their name.
nonisolated enum DeviceSecrets {
    static let store: any SecretStore = {
        #if DEBUG
        if MemOptIsolation.isActive { return IsolatedSecrets() }
        #endif
        return KeychainSecrets(service: "com.yuzeguitar.deck.sync.\(machine)", usesDataProtection: false)
    }()

    private static let machine: String = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let id = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String ?? ""
        return String(Data(id.utf8).sha256Hex.prefix(16))
    }()

    /// The number of this Mac among the devices.
    static func number() throws -> UInt64 {
        if let data = try store.read("number"), data.count == 8 { return data.reduce(0) { $0 << 8 | UInt64($1) } }
        let number = UInt64.random(in: 1...UInt64.max)
        try store.write("number", withUnsafeBytes(of: number.bigEndian) { Data($0) })
        return number
    }
}

#if DEBUG
/// Isolated runs do not touch the Keychain.
private nonisolated struct IsolatedSecrets: SecretStore {
    func read(_ name: String) throws -> Data? { IsolatedKeychain["sync.\(name)"] }
    func write(_ name: String, _ data: Data?) throws { IsolatedKeychain["sync.\(name)"] = data }
}
#endif
