// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIToolService {
    // MARK: - Web Search

    func executeWebSearch(_ call: AIToolCall) async -> AIToolExecutionResult {
        let query = call.parameters["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !query.isEmpty else {
            var updated = call
            updated.result = .object([
                "ok": .bool(false),
                "error": .string("query 不能为空")
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: "搜索失败：query 不能为空")
        }

        let numResults = call.parameters["num_results"]?.intValue ?? 8

        do {
            let result = try await webToolService.search(query: query, numResults: numResults)
            var content = result.content
            if content.count > maxWebContentCharacters {
                content = String(content.prefix(maxWebContentCharacters)) + "\n\n[内容已截断]"
            }

            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(true),
                "query": .string(query),
                "content": .string(content)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("网页搜索完成：%@", comment: "AI tool web search success"), query)
            )
        } catch {
            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(error.localizedDescription)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("网页搜索失败：%@", comment: "AI tool web search failure"), error.localizedDescription)
            )
        }
    }

    // MARK: - Web Fetch

    func executeWebFetch(_ call: AIToolCall) async -> AIToolExecutionResult {
        let urlString = call.parameters["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !urlString.isEmpty else {
            var updated = call
            updated.result = .object([
                "ok": .bool(false),
                "error": .string("url 不能为空")
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: "抓取失败：url 不能为空")
        }

        let format = call.parameters["format"]?.stringValue ?? "markdown"

        do {
            let result = try await webToolService.fetch(url: urlString, format: format)
            var content = result.content
            if content.count > maxWebContentCharacters {
                content = String(content.prefix(maxWebContentCharacters)) + "\n\n[内容已截断]"
            }

            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(true),
                "url": .string(result.url),
                "content_type": .string(result.contentType),
                "content": .string(content)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("网页抓取完成：%@", comment: "AI tool web fetch success"), result.url)
            )
        } catch {
            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "url": .string(urlString),
                "error": .string(error.localizedDescription)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("网页抓取失败：%@", comment: "AI tool web fetch failure"), error.localizedDescription)
            )
        }
    }
}
