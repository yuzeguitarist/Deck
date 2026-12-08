// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// What a tool returned as a model reads it best and cheapest: names and values line by line, texts as
/// they are. JSON would repeat every name and quote every line.
nonisolated struct AIToolResultText {
    private(set) var text = ""

    init(_ result: AIJSONValue) {
        guard var fields = result.objectValue else {
            text = Self.short(result)
            return
        }
        // Redundant fields: success is implied, the count is visible, and the mode is only for the UI.
        if fields["ok"] == .bool(true) || fields["error"] != nil { fields["ok"] = nil }
        (fields["used_mode"], fields["stopped"]) = (nil, nil)
        if fields.values.contains(where: { if case .array = $0 { true } else { false } }) { fields["count"] = nil }
        if fields.isEmpty {
            text = "Done."
        } else if fields.count == 1, case .string(let only)? = fields.values.first {
            text = only.allSatisfy(\.isWhitespace) ? "Empty." : only
        } else {
            text = Self.lines(of: fields).joined(separator: "\n")
        }
    }

    /// Short values first, then lists, then texts of several lines.
    private static func lines(of fields: [String: AIJSONValue]) -> [String] {
        var (short, lists, long): ([String], [String], [String]) = ([], [], [])
        for name in names(of: fields) {
            switch fields[name] ?? .null {
            case .array(let values) where values.contains(where: { $0.objectValue != nil }):
                lists.append(values.isEmpty ? "\(name): none" : "\(name):")
                lists += values.map(row)
            case .array(let values):
                lists.append("\(name): " + (values.isEmpty ? "none" : values.map(Self.short).joined(separator: ", ")))
            case .string(let text) where isLong(text):
                long.append("\(name):\n\(text)")
            case let value:
                short.append("\(name): \(Self.short(value))")
            }
        }
        return short + lists + long
    }

    /// One of several things that were found: what identifies it in a line, then what it says.
    private static func row(_ value: AIJSONValue) -> String {
        guard let fields = value.objectValue else { return "- " + short(value) }
        var (head, body): ([String], [String]) = ([], [])
        for name in names(of: fields) {
            switch fields[name] ?? .null {
            case .string(let text) where isLong(text) || ["text", "snippet"].contains(name): body.append(text)
            case .string(let text) where text.contains(","): head.append("\(name): \"\(text)\"")
            case .array(let values) where !values.contains(where: { $0.objectValue != nil }):
                head.append("\(name): [" + values.map(short).joined(separator: ", ") + "]")
            case let value: head.append("\(name): \(short(value))")
            }
        }
        return (["## " + head.joined(separator: ", ")] + body).joined(separator: "\n")
    }

    /// What a thing is called comes first; the rest always in the same order, for the services' caches.
    private static func names(of fields: [String: AIJSONValue]) -> [String] {
        let first = ["error", "item_id", "id", "plugin_id", "rule_id", "name", "title", "file"]
        return fields.keys.sorted { one, other in
            let (a, b) = (first.firstIndex(of: one) ?? first.count, first.firstIndex(of: other) ?? first.count)
            return a == b ? one < other : a < b
        }
    }

    private static func isLong(_ text: String) -> Bool {
        text.count > 160 || text.contains("\n")
    }

    private static func short(_ value: AIJSONValue) -> String {
        switch value {
        case .string(let text): return text
        case .number(let number): return number.rounded() == number && abs(number) < 1e15 ? String(Int(number)) : String(number)
        case .bool(let isTrue): return isTrue ? "true" : "false"
        case .null: return "null"
        case .array, .object: return value.compactJSON
        }
    }
}

nonisolated extension AIJSONValue {
    /// As JSON without spaces, always in the same order.
    var compactJSON: String {
        let data = try? JSONSerialization.data(withJSONObject: foundationObject, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }
}
