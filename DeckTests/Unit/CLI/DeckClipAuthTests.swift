import Foundation
import Testing

/// Requests from the deckclip CLI are signed; the app must canonicalize arguments exactly
/// like the Rust side or every signed command is rejected.
@Suite("DeckClip request signing")
struct DeckClipAuthTests {
    private static let knownSignature = "2dc7ef3787bd6d167a924543cf8e38e7c3febb077763f9aeafa801ac8cb3c17c"

    private struct Vector {
        let args: Any
        let canonical: String
    }

    private func loadVectors() throws -> [Vector] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/canonical_json_vectors.json")
        let data = try Data(contentsOf: url)
        let rows = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return try rows.map { row in
            Vector(args: try #require(row["args"]), canonical: try #require(row["canonical"] as? String))
        }
    }

    @Test("Canonical JSON matches the shared Rust fixture vectors")
    func canonicalMatchesFixtures() throws {
        let vectors = try loadVectors()
        #expect(!vectors.isEmpty)
        for (index, vector) in vectors.enumerated() {
            #expect(DeckClipAuth.canonicalJSONForSigning(from: vector.args) == vector.canonical, "fixture \(index)")
        }
    }

    @Test("Canonical JSON edge cases")
    func canonicalEdgeCases() {
        let cases: [([String: Any], String)] = [
            (["b": 2, "a": 1], #"{"a":1,"b":2}"#),
            (["x": 3.0], #"{"x":3}"#),
            (["x": 1.5], #"{"x":1.5}"#),
            (["ctl": "\u{01}\t"], #"{"ctl":"\u0001\t"}"#),
            (["k": [Any]()], #"{"k":[]}"#),
        ]
        for (args, expected) in cases {
            #expect(DeckClipAuth.canonicalJSONForSigning(from: args) == expected)
        }
    }

    @Test("Values that cannot be represented in JSON are refused")
    func unsupportedValuesAreRejected() {
        #expect(DeckClipAuth.canonicalJSONForSigning(from: ["d": Date()]) == nil)
        #expect(DeckClipAuth.canonicalJSONForSigning(from: ["n": Double.nan]) == nil)
    }

    @Test("A correct signature is accepted")
    func knownSignatureVerifies() {
        #expect(DeckClipAuth.verifySignature(
            sig: Self.knownSignature, timestamp: 1000, nonce: "abc",
            cmd: "write", args: ["text": "a"], sessionKey: "secret"))
    }

    @Test("Tampering with any signed field invalidates the signature", arguments: [
        (UInt64(1001), "abc", "write", "a", "secret"),
        (UInt64(1000), "abd", "write", "a", "secret"),
        (UInt64(1000), "abc", "read", "a", "secret"),
        (UInt64(1000), "abc", "write", "b", "secret"),
        (UInt64(1000), "abc", "write", "a", "other"),
    ])
    func tamperedRequestIsRejected(timestamp: UInt64, nonce: String, cmd: String, text: String, key: String) {
        #expect(!DeckClipAuth.verifySignature(
            sig: Self.knownSignature, timestamp: timestamp, nonce: nonce,
            cmd: cmd, args: ["text": text], sessionKey: key))
    }

    @Test("Argument key order does not change the signature")
    func keyOrderIsIrrelevant() {
        #expect(DeckClipAuth.verifySignature(
            sig: "0ce03debef13377f96cb5abb22ebd0eeb0988b009792b2be76406e3bd67a9027",
            timestamp: 1000, nonce: "abc", cmd: "write",
            args: ["b": 2, "a": 1], sessionKey: "secret"))
    }

    @Test("Malformed signatures are rejected", arguments: ["", "deadbeef", "not hex at all"])
    func malformedSignature(sig: String) {
        #expect(!DeckClipAuth.verifySignature(
            sig: sig, timestamp: 1000, nonce: "abc", cmd: "write",
            args: ["text": "a"], sessionKey: "secret"))
    }

    @Test("Session tokens are 64 hex characters and unique")
    func sessionTokens() {
        let a = DeckClipAuth.generateSessionToken()
        let b = DeckClipAuth.generateSessionToken()
        #expect(a.count == 64)
        #expect(a.allSatisfy { $0.isHexDigit })
        #expect(a != b)
    }
}
