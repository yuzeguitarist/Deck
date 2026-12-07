// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Something deckclip asked for, and the way to tell it how that goes before it is done.
struct DeckClipRequest: Sendable {
    let command: String
    let connection: DeckClipConnection
    private let id: UInt64
    private let arguments: [String: AIJSONValue]

    nonisolated init?(_ message: [String: Any], connection: DeckClipConnection) {
        guard let id = (message["id"] as? NSNumber)?.uint64Value, let command = message["cmd"] as? String else { return nil }
        self.id = id
        self.command = command
        self.connection = connection
        arguments = (message["args"] as? [String: Any] ?? [:]).mapValues(AIJSONValue.from(any:))
    }

    nonisolated var requestID: UInt64 { id }

    func event(_ name: String, _ data: [String: Any]) {
        connection.send(["id": id, "event": name, "data": data])
    }

    // MARK: - Arguments

    subscript(name: String) -> AIJSONValue? {
        arguments[name] == .null ? nil : arguments[name]
    }

    /// The text without surrounding white space; nil when there is none.
    func string(_ name: String) -> String? {
        let text = arguments[name]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    func requiredString(_ name: String) throws -> String {
        guard let value = string(name) else { throw DeckClipRefusal.badRequest("\(name) is required") }
        return value
    }

    /// The text exactly as it was sent.
    func text(_ name: String) -> String? {
        arguments[name]?.stringValue
    }

    func integer(_ name: String) -> Int? {
        arguments[name]?.intValue
    }

    func integer(_ name: String, default value: Int, in range: ClosedRange<Int>) -> Int {
        min(max(integer(name) ?? value, range.lowerBound), range.upperBound)
    }

    func flag(_ name: String) -> Bool {
        arguments[name] == .bool(true)
    }

    func strings(_ name: String) -> [String]? {
        guard case .array(let values)? = arguments[name] else { return nil }
        return values.compactMap(\.stringValue)
    }

    func itemIDs(_ name: String) throws -> [Int64] {
        guard case .array(let values)? = arguments[name], !values.isEmpty else {
            throw DeckClipRefusal.badRequest("\(name) is required")
        }
        return try values.map { value in
            guard let id = value.intValue else { throw DeckClipRefusal.badRequest("\(name) must be numbers") }
            return Int64(id)
        }
    }
}
