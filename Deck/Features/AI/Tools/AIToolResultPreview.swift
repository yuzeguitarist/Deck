// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// What a finished tool call changed or found, as lines to read. Long results are cut.
struct AIToolResultPreview {
    private static let mostLines = 40
    private static let longestLine = 240

    private(set) var lines: [AIToolApprovalPreview.Line] = []

    init(_ call: AIToolCall) {
        let result = call.result?.objectValue ?? [:]
        if call.tool == AIToolService.scriptTool {
            addScript(call)
            return
        }
        if result["ok"] != .bool(false) {
            lines = AIToolApprovalPreview(call).lines.filter { $0.kind != .warning }
        }
        for name in ["items", "results", "rules", "plugins", "tags", "templates", "entries", "matches"] {
            guard case .array(let rows)? = result[name] else { continue }
            for row in rows { add(Self.summary(of: row)) }
        }
        for name in ["error", "text", "content", "output", "result", "context"] {
            for line in (result[name]?.stringValue ?? "").split(whereSeparator: \.isNewline) { add(String(line)) }
        }
        if lines.count > Self.mostLines {
            lines = lines.prefix(Self.mostLines) + [.init(kind: .label, text: "…")]
        }
    }

    /// What the script was, which tools it called and what came of it.
    private mutating func addScript(_ call: AIToolCall) {
        lines = (call.parameters["code"]?.stringValue ?? "").trimmingCharacters(in: .newlines).components(separatedBy: "\n")
            .prefix(Self.mostLines).map { .init(kind: .text, text: String($0.prefix(Self.longestLine))) }
        if let steps = call.steps, !steps.isEmpty {
            lines.append(.init(kind: .label, text: NSLocalizedString("步骤", comment: "AI script: the tools it called")))
            for step in steps {
                let shown = AIToolPresentation(step)
                let text = [shown.title, shown.detail, shown.outcome].compactMap(\.self).joined(separator: "  ")
                lines.append(.init(kind: shown.state == .failed || shown.state == .denied ? .warning : .text, text: text))
            }
        }
        // The header already says that the script was stopped.
        guard call.result?.objectValue?["stopped"] == nil else { return }
        lines.append(.init(kind: .label, text: NSLocalizedString("结果", comment: "AI script: what it returned")))
        let result = call.result?.stringValue ?? call.result?.objectValue?["error"]?.stringValue ?? ""
        lines += result.components(separatedBy: "\n").prefix(Self.mostLines).map { .init(kind: .text, text: String($0.prefix(Self.longestLine))) }
    }

    private mutating func add(_ text: String?) {
        guard let text, !text.isEmpty, lines.count <= Self.mostLines else { return }
        lines.append(.init(kind: .text, text: text.count > Self.longestLine ? String(text.prefix(Self.longestLine)) + "…" : text))
    }

    /// Title and source of a result.
    private static func summary(of row: AIJSONValue) -> String? {
        guard let fields = row.objectValue else { return row.stringValue }
        func first(_ names: [String]) -> String? {
            names.lazy.compactMap { fields[$0]?.stringValue }.first { !$0.isEmpty }
        }
        let name = first(["title", "name", "plugin_name", "rule_name", "snippet", "text", "url", "id"])
        let origin = first(["app", "app_name", "url"])
        return [name, origin == name ? nil : origin].compactMap(\.self)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .joined(separator: "  ·  ")
    }
}
