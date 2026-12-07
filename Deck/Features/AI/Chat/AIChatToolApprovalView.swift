// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Authorization dialog for write / delete / script-plugin tool calls.

import SwiftUI

struct AIChatToolApprovalView: View {
    let toolCall: AIToolCall
    let onApprove: () -> Void
    let onReject: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var isDelete: Bool {
        toolCall.tool == "delete_clipboard"
    }

    private var isScriptPluginAdd: Bool {
        toolCall.tool == "generate_script_plugin"
    }

    private var isScriptPluginModify: Bool {
        toolCall.tool == "modify_script_plugin"
    }

    private var isScriptPluginDelete: Bool {
        toolCall.tool == "delete_script_plugin"
    }

    private var isScriptPluginRun: Bool {
        toolCall.tool == "run_script_transform"
    }

    private var isSmartRuleAdd: Bool {
        toolCall.tool == "generate_smart_rule"
    }

    private var isSmartRuleModify: Bool {
        toolCall.tool == "modify_smart_rule"
    }

    private var isSmartRuleDelete: Bool {
        toolCall.tool == "delete_smart_rule"
    }

    private var isSmartRuleAction: Bool {
        isSmartRuleAdd || isSmartRuleModify || isSmartRuleDelete
    }

    private var isScriptPluginAction: Bool {
        isScriptPluginAdd || isScriptPluginModify || isScriptPluginDelete || isScriptPluginRun
    }

    private var actionLabel: String {
        if isDelete { return NSLocalizedString("删除", comment: "AI tool approval action: delete") }
        if isScriptPluginDelete { return NSLocalizedString("删除插件", comment: "AI tool approval action: delete plugin") }
        if isScriptPluginModify { return NSLocalizedString("修改插件", comment: "AI tool approval action: modify plugin") }
        if isScriptPluginAdd { return NSLocalizedString("添加插件", comment: "AI tool approval action: add plugin") }
        if isScriptPluginRun { return NSLocalizedString("联网执行", comment: "AI tool approval action: run plugin with network") }
        if isSmartRuleAdd { return NSLocalizedString("添加规则", comment: "AI tool approval action: add smart rule") }
        if isSmartRuleModify { return NSLocalizedString("编辑规则", comment: "Edit rule") }
        if isSmartRuleDelete { return NSLocalizedString("删除", comment: "AI tool approval action: delete") }
        return NSLocalizedString("写入", comment: "AI tool approval action: write")
    }

    private var actionIcon: String {
        if isDelete { return "trash" }
        if isScriptPluginDelete { return "trash" }
        if isScriptPluginModify { return "square.and.pencil" }
        if isScriptPluginAdd { return "puzzlepiece.extension" }
        if isScriptPluginRun { return "network" }
        if isSmartRuleAdd { return "wand.and.stars" }
        if isSmartRuleModify { return "square.and.pencil" }
        if isSmartRuleDelete { return "trash" }
        return "pencil.line"
    }

    private var titleText: String {
        if isScriptPluginAdd {
            return NSLocalizedString("是否允许添加这个 JavaScript 脚本插件？", comment: "AI tool approval title: add plugin")
        }
        if isScriptPluginModify {
            return NSLocalizedString("是否允许修改这个 JavaScript 脚本插件？", comment: "AI tool approval title: modify plugin")
        }
        if isScriptPluginDelete {
            return NSLocalizedString("是否允许删除这个 JavaScript 脚本插件？", comment: "AI tool approval title: delete plugin")
        }
        if isScriptPluginRun {
            return NSLocalizedString("该脚本插件需要网络权限，是否授权并执行？", comment: "AI tool approval title: run plugin with network")
        }
        if isSmartRuleAdd {
            return NSLocalizedString("是否允许添加这条智能规则？", comment: "AI tool approval title: add smart rule")
        }
        if isSmartRuleModify {
            return NSLocalizedString("是否允许修改这条智能规则？", comment: "AI tool approval title: modify smart rule")
        }
        if isSmartRuleDelete {
            return NSLocalizedString("是否允许删除这条智能规则？", comment: "AI tool approval title: delete smart rule")
        }
        return NSLocalizedString("是否允许我执行以下操作？", comment: "AI tool approval title: generic")
    }

    private var approveButtonText: String {
        if isDelete { return NSLocalizedString("删除", comment: "AI tool approval approve button: delete") }
        if isScriptPluginDelete { return NSLocalizedString("允许删除", comment: "AI tool approval approve button: delete plugin") }
        if isScriptPluginModify { return NSLocalizedString("允许修改", comment: "AI tool approval approve button: modify plugin") }
        if isScriptPluginAdd { return NSLocalizedString("允许添加", comment: "AI tool approval approve button: add plugin") }
        if isScriptPluginRun { return NSLocalizedString("授权并执行", comment: "AI tool approval approve button: run plugin with network") }
        if isSmartRuleAdd { return NSLocalizedString("允许添加", comment: "AI tool approval approve button: add smart rule") }
        if isSmartRuleModify { return NSLocalizedString("允许修改", comment: "AI tool approval approve button: modify smart rule") }
        if isSmartRuleDelete { return NSLocalizedString("允许删除", comment: "AI tool approval approve button: delete smart rule") }
        return NSLocalizedString("允许", comment: "AI tool approval approve button: allow")
    }

    private var rejectButtonText: String {
        let cancelText = NSLocalizedString("取消", comment: "AI tool approval reject button: cancel")
        let rejectText = NSLocalizedString("拒绝", comment: "AI tool approval reject button: reject")
        return isDelete ? cancelText : ((isScriptPluginAction || isSmartRuleAction) ? cancelText : rejectText)
    }

    private var approveFillColor: Color {
        if isDelete || isScriptPluginDelete || isSmartRuleDelete { return .red }
        if isScriptPluginAction || isSmartRuleAdd || isSmartRuleModify { return .blue }
        return colorScheme == .dark ? .white : .black
    }

    private var approveTextColor: Color {
        if isDelete || isScriptPluginDelete || isSmartRuleDelete { return .white }
        if isScriptPluginAction || isSmartRuleAdd || isSmartRuleModify { return .white }
        return colorScheme == .dark ? .black : .white
    }

    private var contentPreview: String {
        if isSmartRuleDelete {
            return smartRuleDeletePreviewText()
        }

        if isSmartRuleAdd || isSmartRuleModify {
            return smartRulePreviewText()
        }

        if isScriptPluginAdd {
            let pluginName = toolCall.parameters["plugin_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? NSLocalizedString("未命名插件", comment: "AI tool approval default plugin name")
            let pluginID = toolCall.parameters["plugin_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "-"
            let requiresNetwork = boolParameter(named: "requires_network")
            let networkNote = requiresNetwork
                ? NSLocalizedString("网络权限：已声明（安装后仍需手动授权）", comment: "AI tool approval network note: declared")
                : NSLocalizedString("网络权限：默认关闭", comment: "AI tool approval network note: disabled")
            let idText = String(format: NSLocalizedString("ID: %@", comment: "AI tool approval plugin id"), pluginID)
            return "\(pluginName)\n\(idText)\n\(networkNote)"
        }

        if isScriptPluginModify {
            let pluginName = toolCall.parameters["plugin_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? NSLocalizedString("未知插件", comment: "AI tool approval unknown plugin name")
            let pluginID = toolCall.parameters["plugin_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "-"
            let files = stringArrayParameter(named: "touched_files")
            let filesText: String = {
                if files.isEmpty {
                    return NSLocalizedString("文件：未识别", comment: "AI tool approval files unknown")
                }
                let linePrefix = NSLocalizedString("- %@", comment: "AI tool approval file line")
                let fileLines = files.map { String(format: linePrefix, $0) }.joined(separator: "\n")
                return NSLocalizedString("文件：", comment: "AI tool approval files label") + "\n" + fileLines
            }()

            let idText = String(format: NSLocalizedString("ID: %@", comment: "AI tool approval plugin id"), pluginID)
            var preview = "\(pluginName)\n\(idText)\n\(filesText)"
            if let patchPreview = toolCall.parameters["patch_preview"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !patchPreview.isEmpty {
                let short = patchPreview.count > 240 ? String(patchPreview.prefix(240)) + "..." : patchPreview
                preview += "\n\n" + NSLocalizedString("补丁预览：", comment: "AI tool approval patch preview title") + "\n\(short)"
            }
            return preview
        }

        if isScriptPluginDelete {
            let pluginName = toolCall.parameters["plugin_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? NSLocalizedString("未知插件", comment: "AI tool approval unknown plugin name")
            let pluginID = toolCall.parameters["plugin_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "-"
            let pluginPath = toolCall.parameters["plugin_path"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "-"
            let idText = String(format: NSLocalizedString("ID: %@", comment: "AI tool approval plugin id"), pluginID)
            let pathText = String(format: NSLocalizedString("路径: %@", comment: "AI tool approval plugin path"), pluginPath)
            let noteText = NSLocalizedString("此操作会删除整个插件目录，且不可撤销。", comment: "AI tool approval delete plugin warning")
            return "\(pluginName)\n\(idText)\n\(pathText)\n\(noteText)"
        }

        if isScriptPluginRun {
            let pluginName = toolCall.parameters["plugin_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? NSLocalizedString("未知插件", comment: "AI tool approval unknown plugin name")
            let pluginID = toolCall.parameters["plugin_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "-"
            let inputPreview = toolCall.parameters["input_preview"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let safeInputPreview = inputPreview.isEmpty
                ? NSLocalizedString("（空内容）", comment: "AI tool approval empty content")
                : (inputPreview.count > 180 ? String(inputPreview.prefix(180)) + "..." : inputPreview)
            let idText = String(format: NSLocalizedString("ID: %@", comment: "AI tool approval plugin id"), pluginID)
            let networkText = NSLocalizedString("该插件声明了网络权限。授权后将允许 AI 调用其联网能力。", comment: "AI tool approval run plugin network note")
            let inputText = NSLocalizedString("输入预览：", comment: "AI tool approval run plugin input preview title") + "\n\(safeInputPreview)"
            return "\(pluginName)\n\(idText)\n\(networkText)\n\n\(inputText)"
        }

        if isDelete {
            let text = toolCall.parameters["item_text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty
                ? NSLocalizedString("将删除的内容暂时不可见", comment: "AI tool approval delete content unavailable")
                : text
        } else {
            let text = toolCall.parameters["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let value = text.isEmpty ? NSLocalizedString("（空内容）", comment: "AI tool approval empty content") : text
            if value.count > 50 {
                return String(value.prefix(50)) + "..."
            }
            return value
        }
    }

    private func boolParameter(named key: String) -> Bool {
        guard let value = toolCall.parameters[key] else { return false }
        switch value {
        case .bool(let bool):
            return bool
        case .number(let number):
            return number != 0
        case .string(let text):
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return ["true", "1", "yes", "on"].contains(normalized)
        default:
            return false
        }
    }

    private func stringArrayParameter(named key: String) -> [String] {
        guard let value = toolCall.parameters[key] else { return [] }
        guard case .array(let arrayValues) = value else { return [] }
        return arrayValues.compactMap { element in
            if case .string(let text) = element {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            return nil
        }
    }

    private func smartRulePreviewText() -> String {
        let ruleName = toolCall.parameters["rule_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? NSLocalizedString("未命名规则", comment: "AI tool approval default smart rule name")
        let logicValue = toolCall.parameters["condition_logic"]?.stringValue ?? "all"
        let logicText = logicValue == "any"
            ? NSLocalizedString("任一条件满足时触发", comment: "AI tool approval smart rule logic any")
            : NSLocalizedString("全部条件满足时触发", comment: "AI tool approval smart rule logic all")
        let statusText = boolParameter(named: "is_enabled")
            ? NSLocalizedString("状态：保存后立即启用", comment: "AI tool approval smart rule enabled")
            : NSLocalizedString("状态：保存后先关闭", comment: "AI tool approval smart rule disabled")

        let conditionTitles = previewTitles(named: "conditions")
        let actionTitles = previewTitles(named: "actions")
        let warningTitles = previewTitles(named: "warnings")

        var lines: [String] = [
            ruleName,
            statusText,
            logicText,
            String(
                format: NSLocalizedString("条件 %d 项，动作 %d 项", comment: "AI tool approval smart rule summary counts"),
                conditionTitles.count,
                actionTitles.count
            )
        ]

        if let firstCondition = conditionTitles.first {
            let short = firstCondition.count > 32 ? String(firstCondition.prefix(32)) + "..." : firstCondition
            lines.append(String(format: NSLocalizedString("首条条件：%@", comment: "AI tool approval smart rule first condition"), short))
        }

        if let firstAction = actionTitles.first {
            let short = firstAction.count > 32 ? String(firstAction.prefix(32)) + "..." : firstAction
            lines.append(String(format: NSLocalizedString("首条动作：%@", comment: "AI tool approval smart rule first action"), short))
        }

        if !warningTitles.isEmpty {
            lines.append(NSLocalizedString("含额外提示", comment: "AI tool approval smart rule has warnings"))
        }

        let changeLines = stringArrayParameter(named: "smart_rule_change_summary")
        if !changeLines.isEmpty {
            lines.append("")
            lines.append(contentsOf: changeLines.prefix(4).map { change in
                String(format: NSLocalizedString("变更：%@", comment: "AI tool approval smart rule change summary row"), change)
            })
        }

        return lines.joined(separator: "\n")
    }

    private func smartRuleDeletePreviewText() -> String {
        let ruleName = toolCall.parameters["rule_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? NSLocalizedString("未命名规则", comment: "AI tool approval default smart rule name")
        let logicValue = toolCall.parameters["condition_logic"]?.stringValue ?? "all"
        let logicText = logicValue == "any"
            ? NSLocalizedString("任一条件满足时触发", comment: "AI tool approval smart rule logic any")
            : NSLocalizedString("全部条件满足时触发", comment: "AI tool approval smart rule logic all")
        let statusText = boolParameter(named: "is_enabled")
            ? NSLocalizedString("状态：当前为启用", comment: "AI tool approval smart rule delete enabled")
            : NSLocalizedString("状态：当前为关闭", comment: "AI tool approval smart rule delete disabled")

        let conditionTitles = previewTitles(named: "conditions")
        let actionTitles = previewTitles(named: "actions")

        var lines: [String] = [
            ruleName,
            statusText,
            logicText,
            String(
                format: NSLocalizedString("条件 %d 项，动作 %d 项", comment: "AI tool approval smart rule summary counts"),
                conditionTitles.count,
                actionTitles.count
            ),
            NSLocalizedString("此操作会永久删除该规则，且不可撤销。", comment: "AI tool approval smart rule delete warning")
        ]

        if let firstAction = actionTitles.first {
            let short = firstAction.count > 32 ? String(firstAction.prefix(32)) + "..." : firstAction
            lines.append(String(format: NSLocalizedString("首条动作：%@", comment: "AI tool approval smart rule first action"), short))
        }

        return lines.joined(separator: "\n")
    }

    private func previewTitles(named key: String) -> [String] {
        guard let preview = toolCall.parameters["smart_rule_preview"]?.objectValue,
              let value = preview[key] else {
            return []
        }

        guard case .array(let rows) = value else { return [] }

        return rows.compactMap { row in
            guard let object = row.objectValue,
                  let title = object["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else {
                return nil
            }
            return title
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if isDelete || isScriptPluginDelete || isSmartRuleDelete {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }

                Text(titleText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Rectangle()
                .fill((isDelete || isScriptPluginDelete || isSmartRuleDelete)
                      ? Color.red.opacity(colorScheme == .dark ? 0.3 : 0.2)
                      : Color.primary.opacity(0.1))
                .frame(height: 1)

            HStack(alignment: .top, spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: actionIcon)
                        .font(.system(size: 11))
                    Text(actionLabel)
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle((isDelete || isScriptPluginDelete || isSmartRuleDelete) ? .red : .primary)
                .frame(width: 60, alignment: .leading)

                Text(contentPreview)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            HStack {
                Spacer()

                Button(action: onReject) {
                    Text(rejectButtonText)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06))
                        )
                }
                .buttonStyle(.plain)

                Button(action: onApprove) {
                    Text(approveButtonText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(approveTextColor)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(approveFillColor)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colorScheme == .dark
                      ? Color(white: 0.15).opacity(0.95)
                      : Color(white: 0.98).opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            (isDelete || isScriptPluginDelete || isSmartRuleDelete)
                                ? Color.red.opacity(colorScheme == .dark ? 0.4 : 0.3)
                                : Color.primary.opacity(0.1),
                            lineWidth: 1
                        )
                )
        )
        .shadow(color: (isDelete || isScriptPluginDelete || isSmartRuleDelete) ? .red.opacity(0.08) : .black.opacity(0.08), radius: 8, y: 4)
        .padding(.horizontal, 12)
    }
}
