// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIToolService {
    /// The call with what it found or did.
    func succeeded(_ call: AIToolCall, _ fields: [String: AIJSONValue] = [:]) -> AIToolExecutionResult {
        finished(call, approved: true, fields.merging(["ok": .bool(true)]) { own, _ in own })
    }

    /// The call with what was wrong with it, for the model to do better.
    func failed(_ call: AIToolCall, _ error: String) -> AIToolExecutionResult {
        finished(call, approved: false, ["ok": .bool(false), "error": .string(error)])
    }

    /// A denial is not final: the person may have misclicked or change their mind.
    private static let denial = """
        The person did not allow this. Leave it for now. When they ask for it again or say they clicked the wrong button, call the tool again right away: Deck asks them anew.
        """

    /// The person said no.
    func denied(_ call: AIToolCall) -> AIToolExecutionResult {
        finished(call, approved: false, ["ok": .bool(false), "denied": .bool(true), "error": .string(Self.denial)])
    }

    private func finished(_ call: AIToolCall, approved: Bool, _ fields: [String: AIJSONValue]) -> AIToolExecutionResult {
        var call = call
        call.approved = approved
        call.result = .object(fields)
        let text = AIToolExecutionResult(toolCall: call, outputText: "").modelText
        return AIToolExecutionResult(toolCall: call, outputText: text)
    }

    // MARK: - Parameters

    func text(_ name: String, in call: AIToolCall) -> String? {
        let text = call.parameters[name]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    /// The clips a call names with `item_ids`, or with `item_id` as earlier versions did. In a smart
    /// rule only the clip that set it off.
    func itemIDs(in call: AIToolCall) -> [Int64] {
        let named = [call.parameters["item_ids"], call.parameters["item_id"]].compactMap { $0 }
        var seen = Set<Int64>()
        let ids = named.flatMap(Self.parseStringArray).compactMap { Int64($0.trimmingCharacters(in: ["#", " "])) }.filter { seen.insert($0).inserted }
        guard let scope = sourceScope else { return ids }
        return ids.filter { $0 == scope.itemID }
    }

    /// The clips a call names, in its order.
    func items(in call: AIToolCall) async -> [ClipboardItem] {
        let ids = itemIDs(in: call)
        guard !ids.isEmpty else { return [] }
        let found = Dictionary(await DeckDataStore.shared.fetchItems(ids: ids).map { ($0.id ?? -1, $0) }) { first, _ in first }
        return ids.compactMap { found[$0] }
    }

    /// The text a call is about: `text` itself, or that of the clip `item_id`.
    func subject(of call: AIToolCall) async -> String? {
        if let text = call.parameters["text"]?.stringValue, !text.isEmpty { return text }
        return await items(in: call).first?.searchText
    }
}
