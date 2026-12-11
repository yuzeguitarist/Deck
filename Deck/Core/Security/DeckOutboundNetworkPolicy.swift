// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os.lock

nonisolated enum DeckOutboundNetworkPolicy {
    struct NAT64Prefix: Equatable, Sendable {
        let prefixLength: Int // RFC 6052: 32, 40, 48, 56, 64, or 96
        let bytes: [UInt8]
    }

    private struct NAT64Cache {
        var prefixes: [NAT64Prefix] = []
        var fetchedAt: TimeInterval = -.infinity
    }

    private static let nat64Cache = OSAllocatedUnfairLock(initialState: NAT64Cache())
    private static let nat64CacheTTL: TimeInterval = 60
    private static let rfc6052PrefixLengths = [96, 64, 56, 48, 40, 32]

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
        return isBlockedIPv6Bytes(bytes, nat64Prefixes: activeNAT64Prefixes())
    }

    /// Evaluates IPv6 address bytes against local/reserved ranges, well-known and network-specific
    /// RFC 6052/7050 NAT64 prefixes (`/32`, `/40`, `/48`, `/56`, `/64`, `/96`), IPv4-mapped/translated addresses, 6to4, and Teredo.
    static func isBlockedIPv6Bytes(_ bytes: [UInt8], nat64Prefixes: [NAT64Prefix] = []) -> Bool {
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
        // Network-specific NAT64 prefixes discovered via RFC 7050 (ipv4only.arpa) across all RFC 6052 prefix lengths.
        for prefix in nat64Prefixes {
            if let embedded = extractRFC6052IPv4(from: bytes, matching: prefix),
               isBlockedIPv4(embedded) {
                return true
            }
        }
        // 6to4 (2002::/16) embeds the IPv4 address in bytes 2...5.
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let ipv4 = ipv4Address(from: bytes[2], bytes[3], bytes[4], bytes[5])
            if isBlockedIPv4(ipv4) { return true }
        }
        // Teredo (2001:0000::/32) embeds the bitwise-inverted client IPv4 address in bytes 12...15.
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00 {
            let ipv4 = ipv4Address(from: bytes[12] ^ 0xff, bytes[13] ^ 0xff, bytes[14] ^ 0xff, bytes[15] ^ 0xff)
            if isBlockedIPv4(ipv4) { return true }
        }
        // IPv4-translated (::ffff:0:0:0/96) and IPv4-mapped (::ffff:0:0/96) prefixes.
        let isIPv4Translated = bytes[0..<8].allSatisfy { $0 == 0 }
            && bytes[8] == 0xff
            && bytes[9] == 0xff
            && bytes[10] == 0x00
            && bytes[11] == 0x00
        if isIPv4Translated {
            return isBlockedIPv4(ipv4Address(from: bytes[12], bytes[13], bytes[14], bytes[15]))
        }

        let isIPv4Mapped = bytes[0..<10].allSatisfy { $0 == 0 }
            && bytes[10] == 0xff
            && bytes[11] == 0xff
        if isIPv4Mapped {
            return isBlockedIPv4(ipv4Address(from: bytes[12], bytes[13], bytes[14], bytes[15]))
        }

        return false
    }

    /// Extracts an embedded IPv4 address according to RFC 6052 Section 2.2 when `bytes` starts with `prefix`.
    static func extractRFC6052IPv4(from bytes: [UInt8], matching prefix: NAT64Prefix) -> in_addr? {
        guard bytes.count == 16 else { return nil }
        let prefixByteCount = prefix.prefixLength / 8
        guard prefix.bytes.count == prefixByteCount,
              bytes.prefix(prefixByteCount).elementsEqual(prefix.bytes) else {
            return nil
        }
        guard let octets = rfc6052IPv4Octets(in: bytes, prefixLength: prefix.prefixLength) else {
            return nil
        }
        return ipv4Address(from: octets.0, octets.1, octets.2, octets.3)
    }

    private static func rfc6052IPv4Octets(in bytes: [UInt8], prefixLength: Int) -> (UInt8, UInt8, UInt8, UInt8)? {
        guard bytes.count == 16 else { return nil }
        switch prefixLength {
        case 32:
            guard bytes[8] == 0 else { return nil }
            return (bytes[4], bytes[5], bytes[6], bytes[7])
        case 40:
            guard bytes[8] == 0 else { return nil }
            return (bytes[5], bytes[6], bytes[7], bytes[9])
        case 48:
            guard bytes[8] == 0 else { return nil }
            return (bytes[6], bytes[7], bytes[9], bytes[10])
        case 56:
            guard bytes[8] == 0 else { return nil }
            return (bytes[7], bytes[9], bytes[10], bytes[11])
        case 64:
            guard bytes[8] == 0 else { return nil }
            return (bytes[9], bytes[10], bytes[11], bytes[12])
        case 96:
            return (bytes[12], bytes[13], bytes[14], bytes[15])
        default:
            return nil
        }
    }

    private static func ipv4Address(from b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> in_addr {
        let value = (UInt32(b0) << 24)
            | (UInt32(b1) << 16)
            | (UInt32(b2) << 8)
            | UInt32(b3)
        return in_addr(s_addr: value.bigEndian)
    }

    /// Extracts all candidate RFC 7050 NAT64 prefixes from a single `ipv4only.arpa` AAAA record across all RFC 6052 lengths.
    /// For SSRF defense (RFC 7050 Section 3), collects every matching candidate position fail-closed rather than
    /// stopping at the first match or discarding ambiguous multi-marker answers.
    static func discoverNAT64Prefixes(fromIPv6Bytes bytes: [UInt8]) -> [NAT64Prefix] {
        guard bytes.count == 16 else { return [] }
        var matched: [NAT64Prefix] = []
        for length in rfc6052PrefixLengths {
            guard let octets = rfc6052IPv4Octets(in: bytes, prefixLength: length) else { continue }
            let isRFC7050Marker = (octets.0 == 192 && octets.1 == 0 && octets.2 == 0 && (octets.3 == 170 || octets.3 == 171))
            if isRFC7050Marker {
                let prefix = NAT64Prefix(prefixLength: length, bytes: Array(bytes.prefix(length / 8)))
                if !matched.contains(prefix) {
                    matched.append(prefix)
                }
            }
        }
        return matched
    }

    /// Discovers any active network-specific NAT64 prefix via RFC 7050 (`ipv4only.arpa`) across all RFC 6052 lengths.
    /// Does not cache transient DNS lookup failures or unparseable AAAA responses as an empty prefix set.
    private static func activeNAT64Prefixes() -> [NAT64Prefix] {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = nat64Cache.withLock({ state -> [NAT64Prefix]? in
            now - state.fetchedAt < nat64CacheTTL ? state.prefixes : nil
        }) {
            return cached
        }

        var hints = addrinfo()
        hints.ai_family = AF_INET6
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_ADDRCONFIG

        var results: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo("ipv4only.arpa", nil, &hints, &results)
        var discovered: [NAT64Prefix] = []
        var sawAnyAAAA = false
        if status == 0, let first = results {
            defer { freeaddrinfo(first) }
            var pointer: UnsafeMutablePointer<addrinfo>? = first
            while let current = pointer {
                defer { pointer = current.pointee.ai_next }
                guard let addr = current.pointee.ai_addr, Int32(addr.pointee.sa_family) == AF_INET6 else { continue }
                sawAnyAAAA = true
                let bytes = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { ptr in
                    withUnsafeBytes(of: ptr.pointee.sin6_addr) { Array($0) }
                }
                for prefix in discoverNAT64Prefixes(fromIPv6Bytes: bytes) where !discovered.contains(prefix) {
                    discovered.append(prefix)
                }
            }
        }

        let snapshot = discovered
        // Cache authoritative negative results (`EAI_NONAME`/`EAI_NODATA` or no AAAA records) and valid discoveries;
        // never cache transient resolver failures (`EAI_AGAIN`/`EAI_FAIL`) or unparseable AAAA answers as empty.
        let shouldCache = status == EAI_NONAME || status == EAI_NODATA || (status == 0 && (!sawAnyAAAA || !snapshot.isEmpty))
        if shouldCache {
            nat64Cache.withLock { state in
                state.prefixes = snapshot
                state.fetchedAt = now
            }
        }
        return snapshot
    }
}
