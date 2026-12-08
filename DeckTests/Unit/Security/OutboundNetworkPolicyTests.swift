import Foundation
import Testing

/// AI web fetches must never reach the user's own machine or local network.
@Suite("Outbound network policy")
struct OutboundNetworkPolicyTests {
    nonisolated static let blocked: [String] = [
        "http://localhost:3000",
        "http://LOCALHOST/",
        "http://app.localhost/",
        "http://printer.local/",
        "http://localhost./",
        "http://127.0.0.1:3000",
        "http://0.0.0.0/",
        "http://10.0.0.1",
        "http://172.16.0.1",
        "http://172.31.255.255",
        "http://192.168.2.1",
        "http://169.254.169.254/latest/meta-data",
        "http://100.64.0.1",
        "http://198.18.0.1",
        "http://224.0.0.1",
        "http://[::1]/",
        "http://[::]/",
        "http://[fd00::1]/",
        "http://[fe80::1]/",
        "http://[ff02::1]/",
        "http://[::ffff:127.0.0.1]/",
        "http://[::ffff:192.168.1.1]/",
    ]

    @Test("Loopback, private, link-local and .local targets are blocked", arguments: blocked)
    func blocksPrivateTargets(raw: String) throws {
        let url = try #require(URL(string: raw))
        #expect(DeckOutboundNetworkPolicy.rejectionReason(for: url) != nil)
        #expect(!DeckOutboundNetworkPolicy.isAllowedPublicHTTPURL(url))
    }

    @Test("Non-http schemes are refused with an explanation", arguments: [
        "file:///etc/passwd", "ftp://example.com/", "javascript:alert(1)", "data:text/plain,hi",
    ])
    func blocksOtherSchemes(raw: String) throws {
        let url = try #require(URL(string: raw))
        #expect(DeckOutboundNetworkPolicy.rejectionReason(for: url) == "Only http/https URLs are allowed")
    }

    @Test("A URL without a host is refused")
    func blocksMissingHost() throws {
        let url = try #require(URL(string: "http:///path"))
        #expect(DeckOutboundNetworkPolicy.rejectionReason(for: url) != nil)
    }

    @Test("Blocked hosts are named in the rejection reason")
    func reasonNamesHost() throws {
        let url = try #require(URL(string: "http://192.168.2.1/admin"))
        #expect(DeckOutboundNetworkPolicy.rejectionReason(for: url) == "192.168.2.1")
    }

    @Test("Behind a proxy that makes up addresses, only public names over HTTPS are allowed", arguments: [
        ("example.com", "https", true), ("a.b.co.uk", "https", true), ("example.com", "http", false), ("router.lan", "https", false),
        ("printer", "https", false), ("198.18.0.5", "https", false), ("db.internal", "https", false),
    ])
    func namesBehindProxy(host: String, scheme: String, isAllowed: Bool) {
        #expect(DeckOutboundNetworkPolicy.isReachableThroughProxy(host, scheme: scheme) == isAllowed)
    }

    // IPv4 only: with AI_ADDRCONFIG an IPv6 literal does not resolve on a machine
    // without IPv6 configured, which would make this test depend on the network.
    @Test("Public IP literals over http and https are allowed", arguments: [
        "http://93.184.216.34/", "https://8.8.8.8/dns", "http://172.32.0.1/", "http://100.63.255.255/",
    ])
    func allowsPublicAddresses(raw: String) throws {
        let url = try #require(URL(string: raw))
        #expect(DeckOutboundNetworkPolicy.rejectionReason(for: url) == nil)
        #expect(DeckOutboundNetworkPolicy.isAllowedPublicHTTPURL(url))
    }
}
