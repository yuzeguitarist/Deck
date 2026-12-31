// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension SmartRuleService {
    private struct TextCopy {
        let original: ClipboardItem
        var output: String?

        var text: String { output ?? original.searchText }
        var item: ClipboardItem { output.map(original.replacingPlainText) ?? original }

        mutating func applyBuiltIn(_ name: String) {
            guard let type = TransformType.fromStableCode(name) ?? TransformType(rawValue: name),
                  let result = TextTransformer.shared.transform(text, type: type) else { return }
            output = result
        }
    }

    // Paste Stack can collect while history is paused. Its synchronous capture stays local.
    func transformForStack(_ item: ClipboardItem, actions: [RuleAction]) -> ClipboardItem {
        guard item.pasteboardType == .string else { return item }
        var copy = TextCopy(original: item)
        for case .transform(let name) in actions {
            copy.applyBuiltIn(name)
        }
        return copy.item
    }

    func transformForHistory(
        _ item: ClipboardItem, actions: [RuleAction], sensitive: Bool
    ) async -> (item: ClipboardItem, write: ScriptResult?) {
        guard item.pasteboardType == .string else { return (item, nil) }
        var copy = TextCopy(original: item)
        var write: ScriptResult?
        for case .transform(let name) in actions {
            guard let pluginId = RuleAction.scriptPluginId(fromTransformValue: name) else {
                copy.applyBuiltIn(name)
                continue
            }
            let plugins = ScriptPluginService.shared
            if sensitive, plugins.plugin(by: pluginId)?.requiresNetwork == true { continue }
            let result = await plugins.executeTransformAsync(pluginId: pluginId, input: copy.text)
            guard result.success, let output = result.output else {
                await log.warn("Script plugin '\(pluginId)' failed: \(result.error ?? "missing output")")
                continue
            }
            copy.output = output
            if !sensitive, result.clipboardWrite != nil { write = result }
        }
        return (copy.item, write)
    }
}
