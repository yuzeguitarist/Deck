// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIToolService {
    /// Total length limit for the passages of all results.
    private static let passagesLimit = 8_000

    func executeWebSearch(_ call: AIToolCall) async -> AIToolExecutionResult {
        guard let query = text("query", in: call) else { return failed(call, "query is empty") }
        if await asks(beforeSearching: query) {
            // Automated Smart Rules have no human approver and run with `.full` permissions,
            // so untrusted outbound searches must fail closed instead of bypassing through `mayRun`.
            guard currentExecutionContext?.mode != .smartRule else { return denied(call) }
            guard await mayRun(call, risk: .destroys, scope: "search:" + query.lowercased()) else { return denied(call) }
        }
        do {
            let found = try await webToolService.search(query: query, numResults: call.parameters["num_results"]?.intValue ?? 5)
            let share = isInScript ? .max : Self.passagesLimit / max(found.count, 1)
            let rows = found.map { result -> AIJSONValue in
                var row: [String: AIJSONValue] = [
                    "title": .string(result.title), "url": .string(result.url), "text": .string(String(result.text.prefix(share)))
                ]
                if let date = result.date { row["date"] = .string(date) }
                return .object(row)
            }
            return succeeded(call, ["count": .number(Double(rows.count)), "results": .array(rows)])
        } catch {
            return failed(call, error.localizedDescription)
        }
    }

    func executeWebFetch(_ call: AIToolCall) async -> AIToolExecutionResult {
        guard let url = text("url", in: call) else { return failed(call, "url is empty") }
        // Checked before any DNS lookup, because a host name can carry data as well.
        let trustSnapshot = await currentWebTrust()
        if let trustSnapshot, trustSnapshot.asks(before: url) {
            guard currentExecutionContext?.mode != .smartRule else { return denied(call) }
            let site = URL(string: url.contains("://") ? url : "https://" + url)?.host ?? url
            guard await mayRun(call, risk: .destroys, scope: site) else { return denied(call) }
        }
        let redirectValidator: (@Sendable (URL, URL) -> Bool)?
        if let trustSnapshot {
            redirectValidator = { @Sendable (sourceURL: URL, destinationURL: URL) -> Bool in
                guard trustSnapshot.hasSeenPrivate else { return true }
                if !trustSnapshot.asks(before: destinationURL.absoluteString) { return true }
                return AIWebTrust.isSameHostCanonicalRedirect(from: sourceURL, to: destinationURL)
            }
        } else {
            redirectValidator = nil
        }
        do {
            let page = try await webToolService.fetch(
                url: url,
                format: call.parameters["format"]?.stringValue ?? "markdown",
                shouldFollowRedirect: redirectValidator
            )
            return succeeded(call, part(of: page.content, in: call, most: 20_000))
        } catch {
            return failed(call, error.localizedDescription)
        }
    }
}
