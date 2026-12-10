// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// What a tool call that waits for the person's yes is about to do, as lines to read.
struct AIToolApprovalPreview {
    enum Kind: String {
        case text
        /// Names what the lines after it are.
        case label
        case added
        case removed
        case warning
    }

    struct Line: Equatable {
        let kind: Kind
        let text: String
    }

    private(set) var lines: [Line] = []

    init(_ call: AIToolCall) {
        let parameters = call.parameters
        func string(_ name: String) -> String? {
            let text = parameters[name]?.stringValue?.trimmingCharacters(in: .newlines) ?? ""
            return text.isEmpty ? nil : text
        }
        switch call.tool {
        case "delete_clipboard", "delete_session_context":
            for text in Self.strings(parameters["item_texts"]) { add(.removed, text) }

        case "delete_memory":
            for text in Self.strings(parameters["memories"]) { add(.removed, text) }

        case "record_memory", "save_session_context":
            for name in ["memory", "title", "body"] {
                if let text = string(name) { add(.added, text) }
            }

        case "web_search":
            if let query = string("query") { add(.text, query) }
            add(.warning, NSLocalizedString("此搜索查询包含可能来自私密内容的信息，允许后会发送给外部搜索服务。", comment: "AI approval: a web search query after the AI has seen private content"))

        case "web_fetch":
            if let address = string("url") { add(.text, address) }
            add(.warning, NSLocalizedString("此网址并非由你提供，也不在搜索结果中。打开后，网址中包含的信息会发送给该网站。", comment: "AI approval: an address the AI made up after it has seen private things"))

        case "generate_script_plugin":
            addPlugin(call, as: .label)
            if parameters["overwrite"] == .bool(true) {
                add(.warning, NSLocalizedString("将替换现有的同名插件。", comment: "AI approval: an existing plugin is replaced"))
            }
            if parameters["requires_network"] == .bool(true) {
                add(.warning, NSLocalizedString("此插件需要访问网络。安装后，你可以在设置中允许。", comment: "AI tool approval network note: declared"))
            }
            if let code = string("script_code") { add(.added, code) }

        case "modify_script_plugin":
            addPlugin(call, as: .label)
            addPatch(string("patch") ?? string("patch_preview") ?? "")

        case "delete_script_plugin":
            addPlugin(call, as: .removed)
            add(.warning, NSLocalizedString("此插件的所有文件都将删除。此操作无法撤销。", comment: "AI tool approval delete plugin warning"))

        case "run_script_transform":
            addPlugin(call, as: .label)
            add(.warning, NSLocalizedString("此插件会访问网络。允许后，AI 可以通过它收发数据。", comment: "AI tool approval run plugin network note"))
            if let input = string("input_preview") { add(.text, input) }

        case "generate_smart_rule", "modify_smart_rule", "delete_smart_rule":
            addRule(call)

        default:
            for text in Self.strings(parameters["item_texts"]) { add(.text, text) }
            for name in ["title", "tag", "library"] {
                if let text = string(name) { add(.added, text) }
            }
            if let text = string("text") { add(.added, text) }
        }
    }

    private mutating func addPlugin(_ call: AIToolCall, as kind: Kind) {
        let names = ["plugin_name", "plugin_id"].compactMap { call.parameters[$0]?.stringValue }.filter { !$0.isEmpty }
        if !names.isEmpty { add(kind, names.joined(separator: " · ")) }
    }

    /// The changed lines and those around them, without the marks of the patch format.
    private mutating func addPatch(_ patch: String) {
        for line in patch.components(separatedBy: "\n") {
            if line.hasPrefix("***") {
                if let name = line.split(separator: ":", maxSplits: 1).dropFirst().first { add(.label, name.trimmingCharacters(in: .whitespaces)) }
            } else if line.hasPrefix("@@") {
                let place = line.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
                if !place.isEmpty { add(.label, place) }
            } else {
                add(line.hasPrefix("+") ? .added : line.hasPrefix("-") ? .removed : .text, String(line.dropFirst()))
            }
        }
    }

    private mutating func addRule(_ call: AIToolCall) {
        let isDeletion = call.tool == "delete_smart_rule"
        let rule = call.parameters["smart_rule_preview"]?.objectValue ?? [:]
        func rows(_ name: String) -> [(title: String, detail: String?)] {
            guard case .array(let items)? = rule[name] else { return [] }
            return items.compactMap { item in
                guard let object = item.objectValue,
                      let title = object["title"]?.stringValue else { return nil }
                let detail = object["detail"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (title: title, detail: (detail?.isEmpty == false) ? detail : nil)
            }
        }
        add(isDeletion ? .removed : .text, call.parameters["rule_name"]?.stringValue ?? "")
        let changes = Self.strings(call.parameters["smart_rule_change_summary"])
        for change in changes { add(.added, change) }
        // Always render full resulting conditions, actions (including AI prompt details),
        // and warnings even when a short change summary is present (AI-11).
        for (name, label) in [
            ("conditions", NSLocalizedString("条件", comment: "AI approval: conditions of a smart rule")),
            ("actions", NSLocalizedString("动作", comment: "AI approval: actions of a smart rule"))
        ] {
            let entries = rows(name)
            guard !entries.isEmpty else { continue }
            add(.label, label)
            for entry in entries {
                add(.text, entry.title)
                if let detail = entry.detail {
                    add(.added, detail)
                }
            }
        }
        for warning in rows("warnings") {
            add(.warning, warning.title)
            if let detail = warning.detail {
                add(.warning, detail)
            }
        }
        if isDeletion {
            add(.warning, NSLocalizedString("此规则将删除。此操作无法撤销。", comment: "AI tool approval smart rule delete warning"))
        }
    }

    private mutating func add(_ kind: Kind, _ text: String) {
        for line in text.components(separatedBy: .newlines) { lines.append(Line(kind: kind, text: line)) }
    }

    private static func strings(_ value: AIJSONValue?) -> [String] {
        guard case .array(let values)? = value else { return [] }
        return values.compactMap(\.stringValue)
    }
}
