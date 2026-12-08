import Foundation
import Testing

/// Deck and deckclip must compute the same proofs and frame signatures; `handshake.json` is checked
/// by the Rust tests too.
@Suite("deckclip handshake")
struct DeckClipHandshakeTests {
    private struct Vector: Decodable {
        var shared: String
        var client_nonce: String
        var server_nonce: String
        var server_proof: String
        var client_proof: String
        var bodies: [String]
        var client_macs: [String]
        var server_macs: [String]
    }

    private func vector() throws -> Vector {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/handshake.json")
        return try JSONDecoder().decode(Vector.self, from: Data(contentsOf: url))
    }

    private func data(hex: String) -> Data {
        Data(hexEncoded: hex) ?? Data()
    }

    private func handshake(token: String = "token") -> DeckClipHandshake {
        DeckClipHandshake(token: token, clientNonce: Data(repeating: 1, count: 32), serverNonce: Data(repeating: 2, count: 32))
    }

    @Test("Proofs and signatures match the vector shared with deckclip")
    func matchesSharedVector() throws {
        let vector = try vector()
        let handshake = DeckClipHandshake(
            token: vector.shared, clientNonce: data(hex: vector.client_nonce), serverNonce: data(hex: vector.server_nonce))
        #expect(handshake.serverProof.hexEncoded == vector.server_proof)
        #expect(handshake.clientIsGenuine(data(hex: vector.client_proof)))
        var (client, server) = handshake.frameKeys()
        for (index, body) in vector.bodies.enumerated() {
            #expect(client.open(data(hex: vector.client_macs[index]) + Data(body.utf8)) == Data(body.utf8))
            #expect(server.sign(Data(body.utf8)).hexEncoded == vector.server_macs[index])
        }
    }

    @Test("Only the token proves deckclip, and Deck's own proof does not")
    func proofs() throws {
        let vector = try vector()
        #expect(!handshake().clientIsGenuine(handshake().serverProof))
        #expect(!handshake(token: "other").clientIsGenuine(data(hex: vector.client_proof)))
        #expect(!handshake().clientIsGenuine(Data()))
    }

    @Test("Frames cannot be repeated, reordered, changed or cut short")
    func frames() {
        func keys() -> DeckClipFrameKey { handshake().frameKeys().client }
        var sender = keys()
        let first = sender.sign(Data("first".utf8)) + Data("first".utf8)
        let second = sender.sign(Data("second".utf8)) + Data("second".utf8)

        var receiver = keys()
        #expect(receiver.open(first) == Data("first".utf8))
        #expect(receiver.open(first) == nil)
        receiver = keys()
        #expect(receiver.open(second) == nil)
        receiver = keys()
        #expect(receiver.open(first.dropLast() + Data("T".utf8)) == nil)
        receiver = keys()
        #expect(receiver.open(Data(first.prefix(10))) == nil)
    }
}

@Suite("deckclip frames")
struct DeckClipFrameTests {
    @Test("Frames come out whole whatever pieces they arrive in", arguments: [1, 3, 7, 1000])
    func pieces(size: Int) throws {
        let bodies = [Data("{}".utf8), Data(), Data(repeating: 7, count: 300)]
        let wire = bodies.reduce(Data()) { $0 + DeckClipFrame.header(length: $1.count) + $1 }
        var buffer = DeckClipFrameBuffer()
        var found: [Data] = []
        for start in stride(from: 0, to: wire.count, by: size) {
            buffer.append(wire.subdata(in: start..<min(start + size, wire.count)))
            while let frame = try buffer.next(limit: 300) { found.append(frame) }
        }
        #expect(found == bodies)
    }

    @Test("Other bytes are refused as soon as they differ")
    func notAFrame() {
        var buffer = DeckClipFrameBuffer()
        buffer.append(Data("GET".utf8))
        #expect(throws: DeckClipFrame.Failure.notAFrame) { try buffer.next(limit: 10) }
    }

    @Test("A frame beyond the limit is refused before it arrives")
    func tooLarge() {
        var buffer = DeckClipFrameBuffer()
        buffer.append(DeckClipFrame.header(length: 11))
        #expect(throws: DeckClipFrame.Failure.tooLarge(11)) { try buffer.next(limit: 10) }
    }
}
