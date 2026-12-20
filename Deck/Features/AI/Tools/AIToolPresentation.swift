// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// How a tool call reads to the person, in the chat window and in deckclip.
struct AIToolPresentation {
    enum State: String {
        case running, done, failed, denied, stopped
    }

    let symbol: String
    /// What it does.
    let title: String
    /// What it does it with: search words, a plugin's name, an address.
    let detail: String?
    let state: State
    /// How it went, when there is something to say.
    let outcome: String?

    init(_ call: AIToolCall) {
        (symbol, title) = Self.name(of: call.tool)
        detail = Self.detail(of: call)
        let result = call.result?.objectValue
        let succeeded = result?["ok"] != .bool(false)
        if call.result == nil, call.approved == nil {
            state = .running
        } else if succeeded {
            state = .done
        } else {
            state = result?["denied"] == .bool(true) ? .denied : result?["stopped"] == .bool(true) ? .stopped : .failed
        }
        switch state {
        case .running:
            outcome = nil
        case .denied:
            outcome = NSLocalizedString("已拒绝", comment: "AI tool outcome: the person said no")
        case .stopped:
            outcome = NSLocalizedString("已停止", comment: "AI chat: the answer was stopped before its end")
        case .failed:
            // Error texts are written for the model. They are shown only in the expanded result.
            outcome = NSLocalizedString("无法完成", comment: "AI tool outcome: it failed")
        case .done:
            outcome = result?["count"]?.intValue.map {
                String(format: NSLocalizedString("%lld 条", comment: "AI tool outcome: number of results"), $0)
            }
        }
    }

    private static func name(of tool: String) -> (String, String) {
        switch tool {
        case "search_clipboard": return ("magnifyingglass", NSLocalizedString("搜索剪贴板", comment: "AI tool name"))
        case "read_clipboard": return ("doc.text.magnifyingglass", NSLocalizedString("读取剪贴板记录", comment: "AI tool name"))
        case "clipboard_stats": return ("chart.bar", NSLocalizedString("统计剪贴板记录", comment: "AI tool name"))
        case "write_clipboard": return ("square.and.pencil", NSLocalizedString("保存到剪贴板历史", comment: "AI tool name"))
        case "update_clipboard": return ("tag", NSLocalizedString("更新剪贴板记录", comment: "AI tool name"))
        case "delete_clipboard": return ("trash", NSLocalizedString("删除剪贴板记录", comment: "AI tool name"))
        case "copy_to_pasteboard": return ("doc.on.clipboard", NSLocalizedString("复制到剪贴板", comment: "AI tool name: copy to the system clipboard"))
        case "queue_clipboard": return ("list.number", NSLocalizedString("添加到粘贴队列", comment: "AI tool name"))
        case "transform_text": return ("wand.and.rays", NSLocalizedString("转换文本", comment: "AI tool name"))
        case "list_tags": return ("tag", NSLocalizedString("查看标签", comment: "AI tool name"))
        case "list_templates": return ("square.stack", NSLocalizedString("查看模版", comment: "AI tool name"))
        case "save_template": return ("square.stack.badge.plus", NSLocalizedString("保存模版", comment: "AI tool name"))
        case "list_script_plugins": return ("puzzlepiece.extension", NSLocalizedString("查看脚本插件", comment: "AI tool name"))
        case "read_script_plugin": return ("puzzlepiece.extension", NSLocalizedString("读取脚本插件", comment: "AI tool name"))
        case "run_script_transform": return ("play", NSLocalizedString("运行脚本插件", comment: "AI tool name"))
        case "generate_script_plugin": return ("puzzlepiece.extension", NSLocalizedString("新建脚本插件", comment: "AI tool name"))
        case "modify_script_plugin": return ("puzzlepiece.extension", NSLocalizedString("修改脚本插件", comment: "AI tool name"))
        case "delete_script_plugin": return ("trash", NSLocalizedString("删除脚本插件", comment: "AI tool name"))
        case "list_smart_rules": return ("gearshape.2", NSLocalizedString("查看智能规则", comment: "AI tool name"))
        case "read_smart_rule": return ("gearshape.2", NSLocalizedString("读取智能规则", comment: "AI tool name"))
        case "generate_smart_rule": return ("gearshape.2", NSLocalizedString("新建智能规则", comment: "AI tool name"))
        case "modify_smart_rule": return ("gearshape.2", NSLocalizedString("修改智能规则", comment: "AI tool name"))
        case "delete_smart_rule": return ("trash", NSLocalizedString("删除智能规则", comment: "AI tool name"))
        case "record_memory": return ("brain", NSLocalizedString("保存记忆", comment: "AI tool name: save a memory"))
        case "delete_memory": return ("brain", NSLocalizedString("删除记忆", comment: "AI tool name: delete a memory"))
        case "save_session_context": return ("tray.and.arrow.down", NSLocalizedString("保存工作笔记", comment: "AI tool name"))
        case "read_session_context": return ("tray.and.arrow.up", NSLocalizedString("读取工作笔记", comment: "AI tool name"))
        case "delete_session_context": return ("trash", NSLocalizedString("删除工作笔记", comment: "AI tool name"))
        case "read_skill_detail": return ("book", NSLocalizedString("读取指南", comment: "AI tool name: read a built-in guide"))
        case "look_in_folder": return ("folder", NSLocalizedString("读取文件夹", comment: "AI tool name: look into an attached folder"))
        case "run_script": return ("curlybraces", NSLocalizedString("运行脚本", comment: "AI tool name: run a script that uses other tools"))
        case "web_search": return ("globe", NSLocalizedString("搜索网页", comment: "AI tool name"))
        case "web_fetch": return ("globe", NSLocalizedString("读取网页", comment: "AI tool name"))
        default: return ("wrench.and.screwdriver", tool)
        }
    }

    private static let visibleKeys = [
        "find", "path", "query", "rule_query", "url", "plugin_name", "rule_name", "existing_rule_name", "title", "tag", "library",
        "memory", "operation", "text", "skill_id", "plugin_id", "rule_id"
    ]

    /// The phone expands the same line. Preserve line breaks in commands without sending
    /// raw provider arguments, model context or unrelated search results.
    func expandedDetail(of call: AIToolCall) -> String? {
        var parts = (Self.visibleKeys + ["command", "code", "patch"]).compactMap { call.parameters[$0]?.stringValue }
        if let clips = Self.clips(of: call) { parts += clips }
        if let steps = call.steps {
            parts += steps.map { step in
                let shown = AIToolPresentation(step)
                return [shown.title, shown.detail, shown.outcome].compactMap { $0 }.joined(separator: "  ")
            }
        }
        let text = parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !text.isEmpty else { return detail ?? outcome }
        let limit = 20_000
        guard text.utf8.count > limit else { return text }
        var end = text.utf8.index(text.utf8.startIndex, offsetBy: limit)
        while text.utf8[end] & 0xC0 == 0x80 { text.utf8.formIndex(before: &end) }
        return String(decoding: text.utf8[..<end], as: UTF8.self) + "\n…"
    }

    private static func detail(of call: AIToolCall) -> String? {
        if let steps = call.steps {
            var parts: [(title: String, times: Int)] = []
            for title in steps.map({ name(of: $0.tool).1 }) {
                if parts.last?.title == title { parts[parts.count - 1].times += 1 } else { parts.append((title, 1)) }
            }
            let shown = parts.prefix(4).map { $0.times > 1 ? "\($0.title) ×\($0.times)" : $0.title }.joined(separator: " → ")
            return parts.count > 4 ? shown + " …" : shown.isEmpty ? nil : shown
        }
        if let clips = clips(of: call), let first = clips.first {
            return oneLine(first) + (clips.count > 1 ? " +\(clips.count - 1)" : "")
        }
        for key in visibleKeys {
            guard let value = call.parameters[key]?.stringValue.map(oneLine), !value.isEmpty else { continue }
            return value
        }
        if let ids = call.parameters["item_ids"] {
            return AIToolService.parseStringArray(ids).map { "#" + $0 }.joined(separator: " ")
        }
        return call.parameters["item_id"]?.intValue.map { "#\($0)" }
    }

    /// What the clips say that a call changes, or that it has read.
    private static func clips(of call: AIToolCall) -> [String]? {
        if case .array(let texts)? = call.parameters["item_texts"] { return texts.compactMap(\.stringValue) }
        guard call.tool == "read_clipboard", case .array(let items)? = call.result?.objectValue?["items"] else { return nil }
        return items.compactMap { $0.objectValue?["title"]?.stringValue ?? $0.objectValue?["text"]?.stringValue }
    }

    private static func oneLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 120 ? String(line.prefix(120)) + "…" : line
    }
}
