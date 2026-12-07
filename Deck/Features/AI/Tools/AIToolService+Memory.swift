// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIToolService {
    func executeRecordMemory(_ call: AIToolCall) async -> AIToolExecutionResult {
        let memory = call.parameters["memory"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !memory.isEmpty else {
            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "saved": .bool(false),
                "reason": .string("memory_empty")
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: NSLocalizedString("记忆写入失败：memory 不能为空。", comment: "AI tool record memory failure summary")
            )
        }

        let ttlSeconds = call.parameters["ttl_seconds"]?.intValue
        let context = currentExecutionContext
        let outcome = await memoryService.saveMemoryFromTool(
            content: memory,
            ttlSeconds: ttlSeconds,
            conversationID: context?.conversationID,
            turnID: context?.memoryTurnID
        )

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(outcome.ok),
            "saved": .bool(outcome.saved),
            "reason": .string(outcome.reason),
            "active_count": .number(Double(outcome.activeCount)),
            "memory": outcome.memory.map(AIJSONValue.string) ?? .null
        ])

        let outputText = outcome.saved
            ? "记忆已记录。"
            : "记忆未写入：\(outcome.reason)"
        return AIToolExecutionResult(toolCall: updated, outputText: outputText)
    }

    func executeDeleteMemory(_ call: AIToolCall) async -> AIToolExecutionResult {
        var memoryIDs: [String] = []
        var contents: [String] = []

        if let singleID = call.parameters["memory_id"]?.stringValue {
            memoryIDs.append(singleID)
        }
        if let idArray = call.parameters["memory_ids"] {
            memoryIDs.append(contentsOf: Self.parseStringArray(idArray))
        }
        if let singleMemory = call.parameters["memory"]?.stringValue {
            contents.append(singleMemory)
        }
        if let contentArray = call.parameters["memories"] {
            contents.append(contentsOf: Self.parseStringArray(contentArray))
        }

        let outcome = await memoryService.deleteMemoriesFromTool(
            memoryIDs: memoryIDs,
            contents: contents
        )

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(outcome.ok),
            "deleted": .bool(outcome.deleted),
            "reason": .string(outcome.reason),
            "deleted_count": .number(Double(outcome.deletedCount)),
            "active_count": .number(Double(outcome.activeCount)),
            "deleted_memory_ids": .array(outcome.deletedMemoryIDs.map { .string($0) })
        ])

        let outputText = outcome.deleted
            ? "已删除 \(outcome.deletedCount) 条记忆。"
            : "未删除记忆：\(outcome.reason)"
        return AIToolExecutionResult(toolCall: updated, outputText: outputText)
    }

    func executeSaveSessionContext(_ call: AIToolCall) async -> AIToolExecutionResult {
        let title = call.parameters["title"]?.stringValue ?? ""
        let source = call.parameters["source"]?.stringValue ?? ""
        let body = call.parameters["body"]?.stringValue ?? ""
        let ttlSeconds = call.parameters["ttl_seconds"]?.intValue
        let context = currentExecutionContext

        let outcome = await contextNoteService.saveFromTool(
            title: title,
            source: source,
            body: body,
            ttlSeconds: ttlSeconds,
            conversationID: context?.conversationID,
            turnID: context?.memoryTurnID
        )

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(outcome.ok),
            "saved": .bool(outcome.saved),
            "reason": .string(outcome.reason),
            "active_count": .number(Double(outcome.activeCount)),
            "context_id": outcome.contextId.map(AIJSONValue.string) ?? .null
        ])

        let outputText = outcome.saved
            ? NSLocalizedString("会话上下文已保存。", comment: "AI tool save session context success")
            : String(format: NSLocalizedString("会话上下文未保存：%@", comment: "AI tool save session context failure"), outcome.reason)
        return AIToolExecutionResult(toolCall: updated, outputText: outputText)
    }

    func executeReadSessionContext(_ call: AIToolCall) async -> AIToolExecutionResult {
        let rawID = call.parameters["context_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let id = UUID(uuidString: rawID) else {
            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "reason": .string("invalid_context_id")
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: NSLocalizedString("读取失败：context_id 无效。", comment: "AI tool read session context invalid id")
            )
        }

        let result = await contextNoteService.readFullNote(id: id)

        guard result.ok, let fullBody = result.body else {
            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "reason": .string(result.reason),
                "context_id": result.contextId.map(AIJSONValue.string) ?? .null
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("读取失败：%@", comment: "AI tool read session context failure"), result.reason)
            )
        }

        var snippet = fullBody
        var truncated = false
        if snippet.count > maxToolSnippetCharacters {
            snippet = String(snippet.prefix(maxToolSnippetCharacters))
            truncated = true
        }

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "reason": .string("ok"),
            "context_id": .string(id.uuidString),
            "title": result.title.map(AIJSONValue.string) ?? .null,
            "source": result.source.map(AIJSONValue.string) ?? .null,
            "truncated": .bool(truncated),
            "body": .string(snippet)
        ])

        let summary = truncated
            ? NSLocalizedString("已加载会话上下文（正文已截断）。", comment: "AI tool read session context truncated")
            : NSLocalizedString("已加载会话上下文。", comment: "AI tool read session context ok")
        return AIToolExecutionResult(toolCall: updated, outputText: summary)
    }

    func executeDeleteSessionContext(_ call: AIToolCall) async -> AIToolExecutionResult {
        var ids: [String] = []
        if let single = call.parameters["context_id"]?.stringValue {
            ids.append(single)
        }
        if let arr = call.parameters["context_ids"] {
            ids.append(contentsOf: Self.parseStringArray(arr))
        }

        let outcome = await contextNoteService.deleteFromTool(ids: ids)

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(outcome.ok),
            "deleted": .bool(outcome.deleted),
            "reason": .string(outcome.reason),
            "deleted_count": .number(Double(outcome.deletedCount)),
            "active_count": .number(Double(outcome.activeCount)),
            "deleted_context_ids": .array(outcome.deletedContextIds.map { .string($0) })
        ])

        let outputText = outcome.deleted
            ? String(format: NSLocalizedString("已删除 %d 条会话上下文。", comment: "AI tool delete session context success"), outcome.deletedCount)
            : String(format: NSLocalizedString("未删除会话上下文：%@", comment: "AI tool delete session context failure"), outcome.reason)
        return AIToolExecutionResult(toolCall: updated, outputText: outputText)
    }
}
