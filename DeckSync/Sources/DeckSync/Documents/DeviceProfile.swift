// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// A device that takes part, as the others show it.
public struct DeviceProfile: Hashable, Sendable, Identifiable {
    public enum Model: String, Sendable {
        case mac, phone, tablet
    }

    public let id: String
    public var name: String
    public var model: Model
    /// Whether people may ask its AI from another device.
    public var answersQuestions: Bool
    public var seen: Date

    public init(id: String, name: String, model: Model, answersQuestions: Bool = false, seen: Date) {
        self.id = id
        self.name = name
        self.model = model
        self.answersQuestions = answersQuestions
        self.seen = seen
    }

    public var key: DocumentKey { DocumentKey(.device, id) }

    public init?(id: String, _ document: Document) {
        guard let value = document[Document.content], let reader = try? TaggedReader(value) else { return nil }
        self.init(
            id: id, name: reader.string(1) ?? "", model: reader.string(2).flatMap(Model.init) ?? .mac,
            answersQuestions: (try? reader.int(3)) == 1,
            seen: Date(timeIntervalSince1970: Double((try? reader.int(4)) ?? 0)))
    }

    fileprivate func encoded() -> Data {
        var writer = TaggedWriter()
        writer.put(1, name)
        writer.put(2, model.rawValue)
        writer.put(3, answersQuestions ? 1 : 0)
        writer.put(4, Int(seen.timeIntervalSince1970))
        return writer.data
    }
}

extension Replica.Editor {
    public mutating func write(_ device: DeviceProfile) throws {
        try set(device.key, Document.content, to: device.encoded())
    }
}
