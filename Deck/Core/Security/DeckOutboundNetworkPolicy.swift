// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated enum DeckOutboundNetworkPolicy {
    static func rejectionReason(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return "Only http/https URLs are allowed"
        }

        guard let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return "Missing host"
        }

        let normalizedHost = host
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        if isBlockedHostname(normalizedHost) {
            return host
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_ADDRCONFIG

        var results: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &results)
        guard status == 0, let first = results else {
            return "Unable to resolve host safely: \(host)"
        }
        defer { freeaddrinfo(first) }

        let isProxied = isReachableThroughProxy(normalizedHost, scheme: scheme)
        var resolvedAtLeastOneAddress = false
        var pointer: UnsafeMutablePointer<addrinfo>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ai_next }
            guard let address = current.pointee.ai_addr else { continue }
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                resolvedAtLeastOneAddress = true
                let blocked = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { addr -> Bool in
                    isBlockedIPv4(addr.pointee.sin_addr) && !(isProxied && isProxyAddress(addr.pointee.sin_addr))
                }
                if blocked { return host }
            case AF_INET6:
                resolvedAtLeastOneAddress = true
                let blocked = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { addr -> Bool in
                    isBlockedIPv6(addr.pointee.sin6_addr)
                }
                if blocked { return host }
            default:
                continue
            }
        }

        return resolvedAtLeastOneAddress ? nil : "Unable to resolve host safely: \(host)"
    }

    /// Proxies that work for the whole Mac answer every name with an address from 198.18.0.0/15 and look up
    /// the real one themselves. It cannot be checked then. Over HTTPS it need not be: whoever answers has to
    /// prove that it is this host, which nothing in the local network can for a public name.
    static func isReachableThroughProxy(_ host: String, scheme: String) -> Bool {
        let last = host.split(separator: ".").last.map(String.init) ?? ""
        let isPublicName = host.contains(".") && last.contains(where: \.isLetter) && !host.contains(":")
            && !["lan", "home", "corp", "internal", "intranet", "private", "localdomain", "arpa", "test", "example", "invalid"].contains(last)
        return scheme == "https" && isPublicName
    }

    private static func isProxyAddress(_ address: in_addr) -> Bool {
        UInt32(bigEndian: address.s_addr) >> 17 == 0xC612 >> 1
    }

    static func isAllowedPublicHTTPURL(_ url: URL) -> Bool {
        rejectionReason(for: url) == nil
    }

    private static func isBlockedHostname(_ host: String) -> Bool {
        host == "localhost"
            || host.hasSuffix(".localhost")
            || host == "local"
            || host.hasSuffix(".local")
    }

    private static func isBlockedIPv4(_ address: in_addr) -> Bool {
        let value = UInt32(bigEndian: address.s_addr)
        let b0 = UInt8((value >> 24) & 0xff)
        let b1 = UInt8((value >> 16) & 0xff)

        if b0 == 0 { return true }                              // "this" network
        if b0 == 10 { return true }                             // RFC1918
        if b0 == 127 { return true }                            // loopback
        if b0 == 169, b1 == 254 { return true }                 // link-local
        if b0 == 172, (16...31).contains(b1) { return true }    // RFC1918
        if b0 == 192, b1 == 168 { return true }                 // RFC1918
        if b0 == 100, (64...127).contains(b1) { return true }   // carrier-grade NAT
        if b0 == 198, (b1 == 18 || b1 == 19) { return true }     // benchmarking/private test nets
        if b0 >= 224 { return true }                            // multicast/reserved
        return false
    }

    private static func isBlockedIPv6(_ address: in6_addr) -> Bool {
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        guard bytes.count == 16 else { return true }

        let isUnspecified = bytes.allSatisfy { $0 == 0 }
        let isLoopback = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
        if isUnspecified || isLoopback { return true }
        if (bytes[0] & 0xfe) == 0xfc { return true }            // unique local fc00::/7
        if bytes[0] == 0xfe, (bytes[1] & 0xc0) == 0x80 { return true } // link-local fe80::/10
        if bytes[0] == 0xff { return true }                     // multicast
        // NAT64 well-known (64:ff9b::/96) and local-use (64:ff9b:1::/48) prefixes can reach private IPv4.
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b {
            return true
        }
        // IPv4-translated (::ffff:0:0:0/96) and IPv4-mapped (::ffff:0:0/96) prefixes.
        let isIPv4Translated = bytes[0..<8].allSatisfy { $0 == 0 }
            && bytes[8] == 0xff
            && bytes[9] == 0xff
            && bytes[10] == 0x00
            && bytes[11] == 0x00
        if isIPv4Translated {
            let value = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return isBlockedIPv4(in_addr(s_addr: value.bigEndian))
        }

        let isIPv4Mapped = bytes[0..<10].allSatisfy { $0 == 0 }
            && bytes[10] == 0xff
            && bytes[11] == 0xff
        if isIPv4Mapped {
            let value = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            let ipv4 = in_addr(s_addr: value.bigEndian)
            return isBlockedIPv4(ipv4)
        }

        return false
    }
}
