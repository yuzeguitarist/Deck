// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

extension AIToolService {
    static func parseSearchRequestParameters(_ parameters: [String: AIJSONValue], usual: Int = 10, most: Int = 50) throws -> ParsedAISearchRequest {
        let rawMode = parameters["mode"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "auto"
        guard let mode = AISearchToolMode(rawValue: rawMode) else {
            throw AISearchRequestParseError.invalidMode(rawMode)
        }

        let limit = max(1, min(most, parameters["limit"]?.intValue ?? usual))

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
        if let name = parameters["tag"]?.stringValue?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            let tags = DeckTag.systemTags + DeckUserDefaults.userTags
            guard let tag = tags.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw AISearchRequestParseError.unknownTag(name)
            }
            tagId = tag.id
        } else if parameters["tag_id"] != nil {
            guard let parsedTagId = parameters["tag_id"]?.intValue else {
                throw AISearchRequestParseError.invalidTagId
            }
            tagId = parsedTagId
        } else {
            tagId = -1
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

    /// What the texts of all results take together. Whole texts are there for the asking.
    private static let snippetsLimit = 12_000

    func executeSearch(_ call: AIToolCall) async -> AIToolExecutionResult {
        if let scope = sourceScope {
            let query = (text("query", in: call) ?? "").lowercased()
            let isFound = query.isEmpty || [scope.content, scope.appName, scope.type].contains { $0.lowercased().contains(query) }
            let row: AIJSONValue = .object([
                "item_id": .number(Double(scope.itemID)), "type": .string(scope.type), "app": .string(scope.appName),
                "snippet": .string(String(scope.content.prefix(Self.snippetsLimit)))
            ])
            return succeeded(call, ["count": .number(isFound ? 1 : 0), "items": .array(isFound ? [row] : [])])
        }
        let request: ParsedAISearchRequest
        do {
            request = try Self.parseSearchRequestParameters(call.parameters, usual: isInScript ? 1_000 : 10, most: isInScript ? 1_000 : 50)
        } catch {
            return failed(call, error.localizedDescription)
        }
        let result = await DeckDataStore.shared.searchItemsForAI(
            keyword: request.keyword, typeFilter: request.typeFilter, tagId: request.tagId, ruleFilters: request.ruleFilters,
            preferredMode: request.mode.searchMode, useAutoMode: request.mode.usesAutoFallback, limit: request.limit)
        guard let result else { return failed(call, "The search failed. A regular expression may be invalid.") }

        let found = result.items.filter { !looksLikeSearchRuleItem($0.searchText) }.prefix(request.limit)
        let share = min(max(Self.snippetsLimit / max(found.count, 1), 200), 5_000)
        let rows = found.map { item -> AIJSONValue in
            let text = item.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            var row = description(of: item)
            if isInScript {
                row["text"] = .string(text)
                return .object(row)
            }
            row["snippet"] = .string(String(text.prefix(share)))
            if text.count > share { row["length"] = .number(Double(text.count)) }
            return .object(row)
        }
        var fields: [String: AIJSONValue] = [
            "count": .number(Double(rows.count)), "used_mode": .string(result.usedMode.rawValue), "items": .array(rows)
        ]
        if result.hasMore { fields["more"] = .bool(true) }
        return succeeded(call, fields)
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
        guard let text = text("text", in: call) else { return failed(call, "text is empty") }
        guard await mayRun(call, risk: .changes) else { return denied(call) }
        let item = ClipboardItem.makeFromAI(text: text)
        item.customTitle = ClipboardItem.normalizedCustomTitle(self.text("title", in: call))
        if let name = self.text("tag", in: call) { item.tagId = smartRuleService.tag(named: name)?.id ?? -1 }
        if call.parameters["copy"] == .bool(true) { ClipboardService.shared.paste(item, asPlainText: true) }
        let saved = await withCheckedContinuation { continuation in
            DeckDataStore.shared.insertItem(item, completion: { continuation.resume(returning: $0) }, shouldSyncToCloud: true)
        }
        return succeeded(call, ["item_id": .number(Double(saved.id ?? -1))])
    }

    func executeDelete(_ call: AIToolCall) async -> AIToolExecutionResult {
        guard sourceScope == nil || !itemIDs(in: call).isEmpty else {
            return failed(call, "A smart rule can only delete the item that set it off.")
        }
        let items = await items(in: call)
        guard !items.isEmpty else { return failed(call, "There is no item with this item_id. Search for it first.") }
        let call = naming(items, in: call)
        guard await mayRun(call, risk: .destroys) else { return denied(call) }
        for id in items.compactMap(\.id) { await DeckDataStore.shared.deleteItemById(id: id) }
        return succeeded(call, ["deleted": .number(Double(items.count))])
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
}
