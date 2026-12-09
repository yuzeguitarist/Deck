// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated enum LANNetwork {
    struct IPv4Candidate: Hashable, Sendable {
        let interfaceName: String
        let address: String
        let netmask: String?
        let priority: Int
    }

    private static let ignoredInterfacePrefixes = [
        "lo",      // loopback
        "utun",    // NetworkExtension / VPN tunnels
        "tun",
        "tap",
        "ppp",
        "ipsec",
        "gif",
        "stf",
        "awdl",    // Apple Wireless Direct Link, not routable LAN for this protocol
        "llw",
        "p2p",
        "vmnet",
        "vnic",
        "bridge"   // virtual bridge / proxy-adjacent interfaces; avoid advertising these as LAN endpoints
    ]

    private static let vpnOrProxyInterfacePrefixes = [
        "utun", "tun", "tap", "ppp", "ipsec", "gif", "stf", "vmnet", "vnic"
    ]

    static func displayablePrivateIPv4Addresses() -> [String] {
        privateIPv4Candidates().map { "\($0.interfaceName): \($0.address)" }
    }

    static func hasPrivateIPv4Address(on interfaceName: String) -> Bool {
        privateIPv4Candidates().contains { $0.interfaceName == interfaceName }
    }

    static func shouldConstrainDirectConnection(to host: String, on interfaceName: String) -> Bool {
        guard let reachableInterface = interfaceNameForIPv4ReachableHost(host) else { return false }
        return reachableInterface == interfaceName
    }

    static func interfaceNameForIPv4ReachableHost(_ host: String) -> String? {
        guard let hostValue = ipv4ToUInt32(host), isPrivateIPv4String(host) else { return nil }

        for candidate in privateIPv4Candidates() {
            guard let localValue = ipv4ToUInt32(candidate.address),
                  let maskString = candidate.netmask,
                  let maskValue = ipv4ToUInt32(maskString),
                  maskValue != 0 else {
                continue
            }

            if (hostValue & maskValue) == (localValue & maskValue) {
                return candidate.interfaceName
            }
        }

        return nil
    }

    static func isLikelyVPNOrProxyPresent() -> Bool {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return false }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            let name = String(cString: interface.ifa_name)
            if vpnOrProxyInterfacePrefixes.contains(where: { name.hasPrefix($0) }) {
                return true
            }
            if let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET),
               let ip = numericIPv4String(from: addr),
               isBenchmarkOrProxyIPv4String(ip) {
                return true
            }
        }

        return false
    }

    static func privateIPv4Candidates() -> [IPv4Candidate] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var bestByKey: [String: IPv4Candidate] = [:]

        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            guard let addr = interface.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            let name = String(cString: interface.ifa_name)
            guard isUsableInterfaceName(name), isInterfaceUp(interface.ifa_flags) else { continue }
            guard let ip = numericIPv4String(from: addr), isPrivateIPv4String(ip) else { continue }

            let netmask = interface.ifa_netmask.flatMap { numericIPv4String(from: $0) }
            let candidate = IPv4Candidate(
                interfaceName: name,
                address: ip,
                netmask: netmask,
                priority: priority(interfaceName: name, address: ip)
            )
            let key = "\(name)|\(ip)"
            if let existing = bestByKey[key] {
                if candidate.priority > existing.priority {
                    bestByKey[key] = candidate
                }
            } else {
                bestByKey[key] = candidate
            }
        }

        return bestByKey.values.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            if lhs.interfaceName != rhs.interfaceName { return lhs.interfaceName < rhs.interfaceName }
            return lhs.address < rhs.address
        }
    }

    static func isPrivateIPv4String(_ ip: String) -> Bool {
        guard let value = ipv4ToUInt32(ip) else { return false }
        let b0 = UInt8((value >> 24) & 0xff)
        let b1 = UInt8((value >> 16) & 0xff)

        if b0 == 10 { return true }
        if b0 == 172, (16...31).contains(Int(b1)) { return true }
        if b0 == 192, b1 == 168 { return true }
        return false
    }

    private static func isBenchmarkOrProxyIPv4String(_ ip: String) -> Bool {
        guard let value = ipv4ToUInt32(ip) else { return false }
        let b0 = UInt8((value >> 24) & 0xff)
        let b1 = UInt8((value >> 16) & 0xff)
        return b0 == 198 && (b1 == 18 || b1 == 19)
    }

    private static func isUsableInterfaceName(_ name: String) -> Bool {
        !ignoredInterfacePrefixes.contains { name.hasPrefix($0) }
    }

    private static func isInterfaceUp(_ flags: UInt32) -> Bool {
        (flags & UInt32(IFF_UP)) != 0 && (flags & UInt32(IFF_LOOPBACK)) == 0
    }

    private static func priority(interfaceName: String, address: String) -> Int {
        var score = 0
        if interfaceName == "en0" { score += 120 }
        else if interfaceName.hasPrefix("en") { score += 100 }
        else if interfaceName.hasPrefix("eth") { score += 95 }
        else { score += 50 }

        if address.hasPrefix("192.168.") { score += 12 }
        else if address.hasPrefix("10.") { score += 10 }
        else if address.hasPrefix("172.") { score += 8 }

        return score
    }

    private static func numericIPv4String(from sockaddrPointer: UnsafePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let length = socklen_t(sockaddrPointer.pointee.sa_len)
        guard getnameinfo(
            sockaddrPointer,
            length,
            &host,
            socklen_t(host.count),
            nil,
            0,
            NI_NUMERICHOST
        ) == 0 else {
            return nil
        }
        return String(
            decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )
    }

    private static func ipv4ToUInt32(_ ip: String) -> UInt32? {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard let octet = UInt8(String(part)) else { return nil }
            value = (value << 8) | UInt32(octet)
        }
        return value
    }
}
