// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

extension AIToolService {
    static func parseSearchRequestParameters(_ parameters: [String: AIJSONValue]) throws -> ParsedAISearchRequest {
        let rawMode = parameters["mode"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "auto"
        guard let mode = AISearchToolMode(rawValue: rawMode) else {
            throw AISearchRequestParseError.invalidMode(rawMode)
        }

        let limit = max(1, min(50, parameters["limit"]?.intValue ?? 10))

        let rawQuery = parameters["query"]?.stringValue ?? ""
        let parsedQuery = SearchRuleParser.parseForAISearchText(rawQuery)
        var keyword = parsedQuery.keyword
        var mergedFilters = parsedQuery.ruleFilters

        if let ruleQuery = parameters["rule_query"]?.stringValue,
           !ruleQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsedRuleQuery = SearchRuleParser.parseForAISearchText(ruleQuery)
            if !parsedRuleQuery.keyword.isEmpty {
                if keyword.isEmpty {
                    keyword = parsedRuleQuery.keyword
                } else {
                    keyword = (keyword + " " + parsedRuleQuery.keyword)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            mergedFilters.merge(with: parsedRuleQuery.ruleFilters)
        }

        if let structured = parameters["rule_filters"]?.objectValue {
            let parsedStructured = parseStructuredRuleFilters(structured)
            mergedFilters.merge(with: parsedStructured)
        }

        let typeFilter: [String]?
        if let value = parameters["type_filter"] {
            let allowed = Set(["text", "richText", "code", "url", "file", "image", "color"])
            let values = parseStringArray(value)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { allowed.contains($0) }
            typeFilter = values.isEmpty ? nil : values
        } else {
            typeFilter = nil
        }

        let tagId: Int
        if parameters["tag_id"] != nil {
            guard let parsedTagId = parameters["tag_id"]?.intValue else {
                throw AISearchRequestParseError.invalidTagId
            }
            tagId = parsedTagId
        } else {
            tagId = -1
        }

        guard !keyword.isEmpty || !mergedFilters.isEmpty else {
            throw AISearchRequestParseError.emptyQueryAndRules
        }

        return ParsedAISearchRequest(
            keyword: keyword,
            mode: mode,
            limit: limit,
            typeFilter: typeFilter,
            tagId: tagId,
            ruleFilters: mergedFilters
        )
    }

    func executeSearch(_ call: AIToolCall) async -> AIToolExecutionResult {
        if let scoped = sourceScope {
            return executeScopedSearch(call, scoped: scoped)
        }

        let request: ParsedAISearchRequest
        do {
            request = try Self.parseSearchRequestParameters(call.parameters)
        } catch {
            var updated = call
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(error.localizedDescription)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("搜索失败：%@", comment: "AI tool search failed with localized error"), error.localizedDescription)
            )
        }

        guard let searchResult = await DeckDataStore.shared.searchItemsForAI(
            keyword: request.keyword,
            typeFilter: request.typeFilter,
            tagId: request.tagId,
            ruleFilters: request.ruleFilters,
            preferredMode: request.mode.searchMode,
            useAutoMode: request.mode.usesAutoFallback,
            limit: request.limit
        ) else {
            var updated = call
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("搜索执行失败（可能是正则表达式无效）", comment: "AI tool search execution failed"))
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: NSLocalizedString("搜索失败：搜索执行失败（可能是正则表达式无效）", comment: "AI tool search failure summary")
            )
        }

        let filtered = searchResult.items.filter { item in
            !item.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !looksLikeSearchRuleItem(item.searchText)
        }
        let selected = Array(filtered.prefix(request.limit))

        let resultRows: [AIJSONValue] = selected.map { item in
            .object([
                "item_id": .number(Double(item.id ?? -1)),
                "unique_id": .string(item.uniqueId),
                "type": .string(item.itemType.rawValue),
                "snippet": .string(makeToolSnippet(from: item.searchText)),
                "app_name": .string(item.appName),
                "timestamp": .number(Double(item.timestamp)),
                "tag_id": .number(Double(item.tagId))
            ])
        }

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "count": .number(Double(selected.count)),
            "used_mode": .string(searchResult.usedMode.rawValue),
            "items": .array(resultRows)
        ])

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: selected.isEmpty
                ? NSLocalizedString("未搜索到相关剪贴板记录。", comment: "AI tool search: no clipboard records found")
                : String(format: NSLocalizedString("搜索完成，共找到 %d 条记录。", comment: "AI tool search: found record count"), selected.count)
        )
    }

    private func executeScopedSearch(_ call: AIToolCall, scoped: AIToolScopedSource) -> AIToolExecutionResult {
        let query = call.parameters["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let mode = call.parameters["mode"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "scoped"

        let shouldInclude: Bool = {
            guard !query.isEmpty else { return true }
            let token = query.lowercased()
            return scoped.content.lowercased().contains(token)
                || scoped.appName.lowercased().contains(token)
                || scoped.type.lowercased().contains(token)
                || String(scoped.itemID).contains(token)
        }()

        let rows: [AIJSONValue] = shouldInclude
            ? [
                .object([
                    "item_id": .number(Double(scoped.itemID)),
                    "unique_id": .string(scoped.uniqueID),
                    "type": .string(scoped.type),
                    "snippet": .string(makeToolSnippet(from: scoped.content)),
                    "app_name": .string(scoped.appName),
                    "timestamp": .number(Double(scoped.timestamp)),
                    "tag_id": .number(-1)
                ])
            ]
            : []

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "count": .number(Double(rows.count)),
            "used_mode": .string(mode.isEmpty ? "scoped" : mode),
            "items": .array(rows)
        ])

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: rows.isEmpty
                ? NSLocalizedString("当前 Smart Rule 作用域内未命中记录。", comment: "AI tool search: no scoped Smart Rule match")
                : NSLocalizedString("Smart Rule 作用域搜索完成。", comment: "AI tool search: Smart Rule scoped search complete")
        )
    }

    private static func parseStructuredRuleFilters(_ raw: [String: AIJSONValue]) -> SearchRuleFilters {
        var filters = SearchRuleFilters()
        let normalized = Dictionary(uniqueKeysWithValues: raw.map { ($0.key.lowercased(), $0.value) })

        func value(for keys: [String]) -> AIJSONValue? {
            for key in keys {
                if let value = normalized[key.lowercased()] {
                    return value
                }
            }
            return nil
        }

        func merge(kind: SearchRuleKind, keys: [String], useSizeParser: Bool = false) {
            guard let rawValue = value(for: keys) else { return }
            let parsedValues = useSizeParser
                ? Self.parseSizeExpressions(rawValue)
                : Self.parseStringArray(rawValue)
            let values = parsedValues
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !values.isEmpty else { return }
            if useSizeParser {
                for value in values {
                    filters.merge(with: SearchRuleParser.filters(for: kind, value: value))
                }
            } else {
                let joined = values.joined(separator: "+")
                filters.merge(with: SearchRuleParser.filters(for: kind, value: joined))
            }
        }

        merge(kind: .app, keys: ["app", "apps", "app_names", "include_apps", "include_app_names"])
        merge(kind: .appExclude, keys: ["app_exclude", "apps_exclude", "app_names_exclude", "exclude_apps", "exclude_app_names"])
        merge(kind: .date, keys: ["date", "dates", "date_intervals", "include_dates"])
        merge(kind: .dateExclude, keys: ["date_exclude", "dates_exclude", "date_intervals_exclude", "exclude_dates"])
        merge(kind: .type, keys: ["type", "types", "include_types"])
        merge(kind: .typeExclude, keys: ["type_exclude", "types_exclude", "exclude_types"])
        merge(kind: .lang, keys: ["lang", "language", "languages", "include_languages", "include_langs"])
        merge(kind: .langExclude, keys: ["lang_exclude", "language_exclude", "languages_exclude", "exclude_languages", "exclude_langs"])
        merge(kind: .size, keys: ["len", "size", "sizes", "include_sizes"], useSizeParser: true)
        merge(kind: .sizeExclude, keys: ["len_exclude", "size_exclude", "sizes_exclude", "exclude_sizes"], useSizeParser: true)

        return filters
    }

    static func parseStringArray(_ value: AIJSONValue) -> [String] {
        switch value {
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [trimmed]
        case .number(let number):
            if !number.isFinite { return [] }
            return [String(Int(number.rounded()))]
        case .bool(let bool):
            return [bool ? "true" : "false"]
        case .array(let values):
            return values.flatMap { parseStringArray($0) }
        case .object(let object):
            if let raw = object["raw"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                return [raw]
            }
            return []
        case .null:
            return []
        }
    }

    private static func parseSizeExpressions(_ value: AIJSONValue) -> [String] {
        switch value {
        case .object(let object):
            if let raw = object["raw"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                return [raw]
            }
            let op = object["op"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let numeric = object["value"]?.intValue else { return [] }
            let safeOp = [">", "<", "="].contains(op) ? op : "="
            return ["\(safeOp)\(numeric)"]
        case .array(let values):
            return values.flatMap { parseSizeExpressions($0) }
        default:
            return parseStringArray(value)
        }
    }

    func executeWrite(_ call: AIToolCall) async -> AIToolExecutionResult {
        let text = call.parameters["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            var updated = call
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("text 不能为空", comment: "AI tool write error: text empty"))
            ])
            updated.approved = false
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("写入失败：text 不能为空", comment: "AI tool write failure summary"))
        }

        let approved = await requestApprovalIfNeeded(for: call)
        guard approved else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("用户拒绝写入", comment: "AI tool write denied by user"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("已拒绝写入操作。", comment: "AI tool write denied summary"))
        }

        let savedItem = await withCheckedContinuation { (continuation: CheckedContinuation<ClipboardItem, Never>) in
            Task { @MainActor in
                let data = Data(text.utf8)
                let item = ClipboardItem(
                    pasteboardType: .string,
                    data: data,
                    previewData: nil,
                    timestamp: Int64(Date().timeIntervalSince1970),
                    appPath: "",
                    appName: "Deck AI",
                    searchText: text,
                    contentLength: text.count
                )
                DeckDataStore.shared.insertItem(
                    item,
                    completion: { inserted in
                        continuation.resume(returning: inserted)
                    },
                    shouldSyncToCloud: true
                )
            }
        }

        var updated = call
        updated.approved = true
        var resultObject: [String: AIJSONValue] = [
            "ok": .bool(true),
            "item_id": .number(Double(savedItem.id ?? -1)),
            "unique_id": .string(savedItem.uniqueId)
        ]
        if let scoped = sourceScope {
            resultObject["source_item_id"] = .number(Double(scoped.itemID))
        }
        updated.result = .object(resultObject)

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: NSLocalizedString("已写入新的剪贴板记录。", comment: "AI tool write success summary")
        )
    }

    func executeDelete(_ call: AIToolCall) async -> AIToolExecutionResult {
        guard let itemID = call.parameters["item_id"]?.intValue else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("item_id 缺失或无效", comment: "AI tool delete error: item id missing or invalid"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("删除失败：item_id 无效", comment: "AI tool delete failure: invalid item id"))
        }

        if let scoped = sourceScope, Int64(itemID) != scoped.itemID {
            return smartRuleBlockedResult(
                for: call,
                error: NSLocalizedString("Smart Rule 仅允许操作触发当前规则的条目", comment: "AI tool Smart Rule restriction: only current item allowed"),
                outputText: NSLocalizedString("已拦截：Smart Rule 只能删除当前触发条目。", comment: "AI tool Smart Rule restriction summary for delete")
            )
        }

        let targets = await DeckDataStore.shared.fetchItems(ids: [Int64(itemID)])
        guard let target = targets.first else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("记录不存在", comment: "AI tool delete error: record not found"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("删除失败：记录不存在", comment: "AI tool delete failure: record not found"))
        }

        let allowedTypes: Set<ClipItemType> = [.text, .url, .code, .color]
        guard allowedTypes.contains(target.itemType) else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("该类型不允许删除", comment: "AI tool delete error: unsupported type"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("删除失败：仅支持删除文本/链接/代码/颜色记录", comment: "AI tool delete failure: unsupported type summary"))
        }

        var approvalCall = call
        let targetText = makeToolSnippet(from: target.searchText)
        approvalCall.parameters["item_text"] = .string(targetText)
        approvalCall.parameters["item_type"] = .string(target.itemType.rawValue)

        let approved = await requestApprovalIfNeeded(for: approvalCall)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("用户取消删除", comment: "AI tool delete cancelled by user"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("已取消删除操作。", comment: "AI tool delete cancelled summary"))
        }

        await DeckDataStore.shared.deleteItemById(id: Int64(itemID))

        var updated = approvalCall
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "deleted_item_id": .number(Double(itemID))
        ])

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: NSLocalizedString("记录已删除。", comment: "AI tool delete success summary")
        )
    }

    private func looksLikeSearchRuleItem(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.hasPrefix("/") else { return false }
        let knownPrefixes = [
            "/app:", "/type:", "/date:", "/lang:", "/len:", "/size:",
            "/-app:", "/-type:", "/-date:", "/-lang:", "/-len:", "/-size:"
        ]
        return knownPrefixes.contains { trimmed.hasPrefix($0) }
    }

    func makeToolSnippet(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var snippet = trimmed
        if snippet.count > maxToolSnippetCharacters {
            snippet = String(snippet.prefix(maxToolSnippetCharacters))
        }
        return snippet
    }
}
