// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIToolService {
    static let folderTool = "look_in_folder"

    func executeLookInFolder(_ call: AIToolCall) async -> AIToolExecutionResult {
        let reader = AIFolderReader(currentExecutionContext?.folders ?? [])
        let pattern = text("files", in: call)
        do {
            let place = try reader.place(call.parameters["path"]?.stringValue ?? "")
            if let words = text("find", in: call) {
                let (matches, hasMore) = try await reader.find(words, below: place, in: pattern, limit: isInScript ? 20_000 : 80, perFile: isInScript ? .max : 20)
                var fields: [String: AIJSONValue] = ["count": .number(Double(matches.count)), "matches": found(matches)]
                if hasMore { fields["more"] = .bool(true) }
                return succeeded(call, fields)
            }
            if reader.isFolder(place) {
                let entries = try await Task.detached { try reader.list(place, matching: pattern) }.value
                return succeeded(call, ["count": .number(Double(entries.count)), "entries": listed(entries)])
            }
            return succeeded(call, part(of: try await reader.text(of: place), in: call, most: 40_000))
        } catch {
            return failed(call, error.localizedDescription)
        }
    }

    /// Returns structured fields for scripts and formatted text for models.
    private func found(_ matches: [AIFolderReader.Match]) -> AIJSONValue {
        .array(matches.map { match in
            isInScript
                ? .object(["file": .string(match.file), "line": .number(Double(match.line)), "text": .string(match.text)])
                : .string("\(match.file):\(match.line): \(match.text)")
        })
    }

    private func listed(_ entries: [AIFolderReader.Entry]) -> AIJSONValue {
        if isInScript { return .array(entries.map { .object(["path": .string($0.path), "size": $0.size.map { .number(Double($0)) } ?? .null]) }) }
        let shown = entries.prefix(300).map { AIJSONValue.string(AIFolderReader.line($0)) }
        return .array(shown + (entries.count > 300 ? [.string("… and \(entries.count - 300) more")] : []))
    }

    /// A long text from `offset` on, as much as a model should get at once; a script gets all of it.
    func part(of text: String, in call: AIToolCall, most: Int) -> [String: AIJSONValue] {
        let start = max(0, call.parameters["offset"]?.intValue ?? 0)
        let shown = text.dropFirst(start).prefix(isInScript ? .max : most)
        var fields: [String: AIJSONValue] = ["text": .string(String(shown))]
        if start + shown.count < text.count {
            fields["next_offset"] = .number(Double(start + shown.count))
            fields["length"] = .number(Double(text.count))
        }
        return fields
    }
}
