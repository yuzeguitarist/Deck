// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// What travels in the frames of a connection.
enum NearbyMessage {
    case hello(device: String)
    case documents([(DocumentKey, Document)])
    case relay(RelayMessage)

    func encoded() throws -> Data {
        var writer = ByteWriter()
        switch self {
        case .hello(let device):
            writer.byte(1)
            writer.string(device)
        case .documents(let documents):
            writer.byte(2)
            writer.varint(UInt64(documents.count))
            for (key, document) in documents {
                writer.byte(key.kind.rawValue)
                writer.string(key.id)
                writer.bytes(document.encoded())
            }
        case .relay(let message):
            writer.byte(3)
            writer.bytes(try JSONEncoder().encode(message))
        }
        return writer.data
    }

    /// Nil for something that a newer Deck sent.
    init?(decoding data: Data) throws {
        var reader = ByteReader(data)
        switch try reader.byte() {
        case 1: self = .hello(device: try reader.string())
        case 2:
            var documents: [(DocumentKey, Document)] = []
            for _ in 0..<(try reader.varint()) {
                let kind = DocumentKey.Kind(rawValue: try reader.byte())
                let id = try reader.string()
                let document = try Document(decoding: try reader.bytes())
                if let kind { documents.append((DocumentKey(kind, id), document)) }
            }
            self = .documents(documents)
        case 3: self = .relay(try JSONDecoder().decode(RelayMessage.self, from: try reader.bytes()))
        default: return nil
        }
    }
}
