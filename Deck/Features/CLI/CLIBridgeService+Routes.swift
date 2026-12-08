// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

extension CLIBridgeService {
    enum CLIBridgeTagError: LocalizedError {
        case invalidTagId
        case emptyTag
        case unknownTag(String)

        var errorDescription: String? {
            switch self {
            case .invalidTagId:
                return "Invalid tagId"
            case .emptyTag:
                return "Tag is empty"
            case .unknownTag(let name):
                return "Unknown tag: \(name)"
            }
        }
    }

    static func handleRequest(
        _ request: CLIBridgeRequest,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) {
        let method = request.method.uppercased()
        let path = request.path

        switch method {
        case "GET":
            switch path {
            case "/health":
                respond(.ok("ok"))
            case "/last":
                Task {
                    let items = await DeckDataStore.shared.fetchRecentItems(limit: 1, types: [])
                    guard let item = items.first else {
                        respond(.noContent())
                        return
                    }
                    let text = item.searchText
                    if text.isEmpty {
                        respond(.noContent())
                    } else {
                        respond(.ok(text))
                    }
                }
            default:
                respond(.notFound())
            }
        case "POST":
            switch path {
            case "/clip", "/":
                Task {
                    let isPaused = await MainActor.run { ClipboardService.shared.isPaused }
                    if isPaused {
                        respond(.locked("Clipboard recording is paused"))
                        return
                    }

                    let text = String(decoding: request.body, as: UTF8.self)
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        respond(.badRequest("Empty body"))
                        return
                    }

                    let tagResult = resolveTagId(from: request.query)
                    switch tagResult {
                    case .failure(let error):
                        respond(.badRequest(error.localizedDescription))
                        return
                    case .success(let tagId):
                        let item = makeTextItem(text: text, tagId: tagId)
                        let applySmartRules = shouldApplySmartRules(from: request.query)
                        await MainActor.run {
                            if applySmartRules {
                                DeckDataStore.shared.addParsedItemWithRules(item)
                            } else {
                                DeckDataStore.shared.insertItem(item)
                            }
                        }
                        respond(.ok("ok"))
                    }
                }
            case "/ai/run":
                Task {
                    await handleAIRunRequest(request, respond: respond)
                }
            case "/ai/search":
                Task {
                    await handleAISearchRequest(request, respond: respond)
                }
            case "/ai/transform":
                Task {
                    await handleAITransformRequest(request, respond: respond)
                }
            case "/panel/toggle":
                Task { @MainActor in
                    DeckCLIBridgeActions.togglePanel()
                    respond(.ok("ok"))
                }
            case "/paste/quick":
                Task {
                    await handlePasteQuickRequest(request, respond: respond)
                }
            default:
                respond(.notFound())
            }
        default:
            respond(.methodNotAllowed(allowed: "GET, POST"))
        }
    }

    static func handlePasteQuickRequest(
        _ request: CLIBridgeRequest,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) async {
        let decodedBody: CLIBridgePasteQuickRequest? = {
            guard !request.body.isEmpty else { return nil }
            return try? JSONDecoder().decode(CLIBridgePasteQuickRequest.self, from: request.body)
        }()

        let indexFromQuery = request.query["index"].flatMap { Int($0) }
            ?? request.query["n"].flatMap { Int($0) }

        let index = decodedBody?.index ?? indexFromQuery
        guard let index, (1...9).contains(index) else {
            respond(.badRequest("index must be 1–9 (query ?index= or JSON body)"))
            return
        }

        let asPlainText: Bool = {
            if let v = decodedBody?.asPlainText { return v }
            if let s = request.query["asPlainText"] { return parseBoolQuery(s) ?? false }
            return false
        }()

        let pasteboardOnly: Bool = {
            if let v = decodedBody?.pasteboardOnly { return v }
            if let s = request.query["pasteboardOnly"] { return parseBoolQuery(s) ?? false }
            return false
        }()

        let targetBundleId: String? = {
            let d = decodedBody?.targetBundleId?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let d, !d.isEmpty { return d }
            let q = request.query["targetBundleId"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let q, !q.isEmpty { return q }
            return nil
        }()

        let selectedItemId: ClipboardItem.ID? = {
            if let id = decodedBody?.selectedItemId { return id }
            if let s = request.query["selectedItemId"], let v = Int64(s) { return v }
            return nil
        }()

        let result = await DeckCLIBridgeActions.quickPaste(
            index: index,
            selectedItemId: selectedItemId,
            asPlainText: asPlainText,
            pasteboardOnly: pasteboardOnly,
            targetBundleId: targetBundleId
        )

        switch result {
        case .success:
            respond(.ok("ok"))
        case .failure(let e):
            switch e {
            case .authenticationRequired:
                respond(.forbidden(e.localizedDescription))
            case .indexOutOfRange, .targetAppUnavailable:
                respond(.badRequest(e.localizedDescription))
            }
        }
    }

    static func parseBoolQuery(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return nil
        }
    }

    static func handleAIRunRequest(
        _ request: CLIBridgeRequest,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) async {
        let decodedResult = decodeJSONBody(CLIBridgeAIRunRequest.self, from: request.body)
        guard let decoded = decodedResult.value else {
            if let response = decodedResult.response {
                respond(response)
            } else {
                respond(.badRequest("Invalid JSON body"))
            }
            return
        }

        guard let prompt = normalizedNonEmpty(decoded.prompt) else {
            respond(.badRequest("prompt 不能为空"))
            return
        }

        let userText = composeAIRunInput(
            prompt: prompt,
            text: decoded.text,
            intent: decoded.intent,
            provider: decoded.provider
        )

        do {
            let ai = try await executeAI(userText: userText, attachmentText: decoded.attachment)
            var savedItemId: Int64?

            if decoded.autoSave == true {
                guard let textToSave = normalizedNonEmpty(ai.assistantText) else {
                    respond(.badRequest("AI 返回为空，无法保存"))
                    return
                }
                let saveResult = await saveAIOutputText(
                    textToSave,
                    tagId: decoded.tagId ?? -1,
                    sourcePath: "cli://localhost/ai/run"
                )
                if let response = saveResult.response {
                    respond(response)
                    return
                }
                savedItemId = saveResult.value?.id
            }

            let payload = CLIBridgeAIResponsePayload(
                ok: true,
                endpoint: "ai/run",
                conversationId: ai.conversationId.uuidString,
                text: ai.assistantText,
                toolCalls: summarizeToolCalls(ai.toolCalls),
                searchResult: nil,
                pluginId: nil,
                pluginOutput: nil,
                templateId: nil,
                savedItemId: savedItemId,
                warning: nil
            )
            respondJSON(payload, respond: respond)
        } catch {
            respond(.internalServerError(error.localizedDescription))
        }
    }

    static func handleAISearchRequest(
        _ request: CLIBridgeRequest,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) async {
        let decodedResult = decodeJSONBody(CLIBridgeAISearchRequest.self, from: request.body)
        guard let decoded = decodedResult.value else {
            if let response = decodedResult.response {
                respond(response)
            } else {
                respond(.badRequest("Invalid JSON body"))
            }
            return
        }

        guard let prompt = normalizedNonEmpty(decoded.prompt) else {
            respond(.badRequest("prompt 不能为空"))
            return
        }
        guard let query = normalizedNonEmpty(decoded.query) else {
            respond(.badRequest("query 不能为空"))
            return
        }
        guard let mode = normalizedSearchMode(decoded.mode) else {
            respond(.badRequest("mode 无效，只支持 auto/exact/fuzzy/regex/mixed/semantic"))
            return
        }

        let limit = max(1, min(decoded.limit ?? 10, 50))
        let userText = composeAISearchInput(prompt: prompt, query: query, mode: mode, limit: limit)

        do {
            let ai = try await executeAI(userText: userText, attachmentText: nil)
            let searchResult = latestSearchResult(from: ai.toolCalls)
            let warning = searchResult == nil ? "AI 本次未返回 search_clipboard 工具结果" : nil

            let payload = CLIBridgeAIResponsePayload(
                ok: true,
                endpoint: "ai/search",
                conversationId: ai.conversationId.uuidString,
                text: ai.assistantText,
                toolCalls: summarizeToolCalls(ai.toolCalls),
                searchResult: searchResult,
                pluginId: nil,
                pluginOutput: nil,
                templateId: nil,
                savedItemId: nil,
                warning: warning
            )
            respondJSON(payload, respond: respond)
        } catch {
            respond(.internalServerError(error.localizedDescription))
        }
    }

    static func handleAITransformRequest(
        _ request: CLIBridgeRequest,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) async {
        let decodedResult = decodeJSONBody(CLIBridgeAITransformRequest.self, from: request.body)
        guard let decoded = decodedResult.value else {
            if let response = decodedResult.response {
                respond(response)
            } else {
                respond(.badRequest("Invalid JSON body"))
            }
            return
        }

        guard let prompt = normalizedNonEmpty(decoded.prompt) else {
            respond(.badRequest("prompt 不能为空"))
            return
        }
        guard let sourceText = normalizedNonEmpty(decoded.text) else {
            respond(.badRequest("text 不能为空"))
            return
        }

        let pluginId = normalizedNonEmpty(decoded.pluginId)
        let templateId = normalizedNonEmpty(decoded.templateId)

        var workingText = sourceText
        var pluginOutput: String?
        if let pluginId {
            let pluginResult = await ScriptPluginService.shared.executeTransformAsync(
                pluginId: pluginId,
                input: sourceText
            )
            guard pluginResult.success else {
                let message = pluginResult.error?.trimmingCharacters(in: .whitespacesAndNewlines)
                respond(.badRequest("插件执行失败：\(message?.isEmpty == false ? message! : "未知错误")"))
                return
            }
            guard let pluginText = normalizedNonEmpty(pluginResult.output) else {
                respond(.badRequest("插件执行成功，但输出为空"))
                return
            }
            pluginOutput = pluginText
            workingText = pluginText
        }

        let userText = composeAITransformInput(
            prompt: prompt,
            sourceText: sourceText,
            workingText: workingText,
            pluginId: pluginId,
            templateId: templateId
        )

        do {
            let ai = try await executeAI(userText: userText, attachmentText: nil)
            var savedItemId: Int64?

            if decoded.autoSave == true {
                guard let textToSave = normalizedNonEmpty(ai.assistantText) else {
                    respond(.badRequest("AI 返回为空，无法保存"))
                    return
                }
                let saveResult = await saveAIOutputText(
                    textToSave,
                    tagId: decoded.tagId ?? -1,
                    sourcePath: "cli://localhost/ai/transform"
                )
                if let response = saveResult.response {
                    respond(response)
                    return
                }
                savedItemId = saveResult.value?.id
            }

            let payload = CLIBridgeAIResponsePayload(
                ok: true,
                endpoint: "ai/transform",
                conversationId: ai.conversationId.uuidString,
                text: ai.assistantText,
                toolCalls: summarizeToolCalls(ai.toolCalls),
                searchResult: nil,
                pluginId: pluginId,
                pluginOutput: pluginOutput,
                templateId: templateId,
                savedItemId: savedItemId,
                warning: nil
            )
            respondJSON(payload, respond: respond)
        } catch {
            respond(.internalServerError(error.localizedDescription))
        }
    }

    static func decodeJSONBody<T: Decodable>(
        _ type: T.Type,
        from body: Data
    ) -> (value: T?, response: CLIBridgeResponse?) {
        guard !body.isEmpty else { return (nil, .badRequest("Empty body")) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return (try decoder.decode(type, from: body), nil)
        } catch {
            return (nil, .badRequest("Invalid JSON body: \(error.localizedDescription)"))
        }
    }

    static func normalizedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalizedSearchMode(_ rawMode: String?) -> String? {
        guard let rawMode = normalizedNonEmpty(rawMode) else { return "auto" }
        let normalized = rawMode.lowercased()
        let allowed = Set(["auto", "exact", "fuzzy", "regex", "mixed", "semantic"])
        return allowed.contains(normalized) ? normalized : nil
    }

    static func composeAIRunInput(
        prompt: String,
        text: String?,
        intent: String?,
        provider: String?
    ) -> String {
        var sections: [String] = [
            "External request prompt:\n\(prompt)"
        ]

        if let intent = normalizedNonEmpty(intent) {
            sections.append("Intent: \(intent)")
        }
        if let provider = normalizedNonEmpty(provider) {
            sections.append("Provider preference (reference only): \(provider)")
        }
        if let text = normalizedNonEmpty(text) {
            sections.append("Input text:\n\(text)")
        }
        sections.append("Please return the final actionable result directly.")

        return sections.joined(separator: "\n\n")
    }

    static func composeAISearchInput(
        prompt: String,
        query: String,
        mode: String,
        limit: Int
    ) -> String {
        """
        External request prompt:
        \(prompt)

        Complete one clipboard search and follow these rules strictly:
        1. You must call the search_clipboard tool.
        2. Use fixed tool parameters: query=\(query), mode=\(mode), limit=\(limit).
        3. Output a short conclusion first, then list key item_id values.
        """
    }

    static func composeAITransformInput(
        prompt: String,
        sourceText: String,
        workingText: String,
        pluginId: String?,
        templateId: String?
    ) -> String {
        var sections: [String] = [
            "External request prompt:\n\(prompt)",
            "Original text:\n\(sourceText)"
        ]

        if let pluginId {
            sections.append("Plugin executed before AI: \(pluginId)")
            sections.append("Plugin output:\n\(workingText)")
        } else {
            sections.append("Text to process:\n\(workingText)")
        }

        if let templateId {
            sections.append("Template ID: \(templateId)")
        }

        sections.append("Please produce the final transformed output based on the content above.")
        return sections.joined(separator: "\n\n")
    }

    static func executeAI(
        userText: String,
        attachmentText: String?
    ) async throws -> CLIBridgeAIExecutionSummary {
        let attachment: AIMessageAttachment?
        if let attachmentText = normalizedNonEmpty(attachmentText) {
            let preview = attachmentText.count > 80 ? String(attachmentText.prefix(80)) : attachmentText
            attachment = AIMessageAttachment(
                type: .text,
                displayText: preview,
                fullContent: attachmentText,
                ocrText: nil,
                sourceItemId: nil
            )
        } else {
            attachment = nil
        }

        let (conversation, stream) = try await AIService.shared.sendUserMessage(
            text: userText,
            attachments: attachment.map { [$0] } ?? [],
            in: nil
        )

        var streamedText = ""
        var doneMessage: AIMessage?
        var toolCalls: [AIToolCall] = []
        var streamError: Error?

        for try await event in stream {
            switch event {
            case .textDelta(let delta):
                streamedText.append(delta)
            case .toolCall(let call):
                toolCalls.append(call)
            case .conversationUpdated:
                continue
            case .compacting, .compactCompleted, .toolProgress, .toolRound:
                continue
            case .done(let message):
                doneMessage = message
            case .error(let error):
                streamError = error
            }
        }

        let finalText: String
        if !streamedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            finalText = streamedText
        } else if let doneText = doneMessage?.content.text {
            finalText = doneText
        } else {
            finalText = ""
        }

        if let streamError,
           finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw streamError
        }

        return CLIBridgeAIExecutionSummary(
            conversationId: conversation.id,
            assistantText: finalText,
            toolCalls: toolCalls
        )
    }

    static func summarizeToolCalls(_ calls: [AIToolCall]) -> [CLIBridgeAIToolCallSummary] {
        calls.map {
            CLIBridgeAIToolCallSummary(
                id: $0.id,
                tool: $0.tool,
                parameters: $0.parameters,
                result: $0.result,
                approved: $0.approved
            )
        }
    }

    static func latestSearchResult(from calls: [AIToolCall]) -> AIJSONValue? {
        for call in calls.reversed() where call.tool == "search_clipboard" {
            if let result = call.result {
                return result
            }
        }
        return nil
    }

    static func respondJSON<T: Encodable>(
        _ payload: T,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) {
        let encoder = JSONEncoder()
        do {
            let data = try encoder.encode(payload)
            if data.count > CLIBridgeService.maxResponseBytes {
                respond(.payloadTooLarge())
            } else {
                respond(.okData(data))
            }
        } catch {
            respond(.internalServerError("JSON encode failed: \(error.localizedDescription)"))
        }
    }

    static func saveAIOutputText(
        _ text: String,
        tagId: Int,
        sourcePath: String
    ) async -> (value: ClipboardItem?, response: CLIBridgeResponse?) {
        let isPaused = await MainActor.run { ClipboardService.shared.isPaused }
        guard !isPaused else {
            return (nil, .locked("Clipboard recording is paused"))
        }

        let saved: ClipboardItem = await withCheckedContinuation { continuation in
            Task { @MainActor in
                let item = makeTextItem(
                    text: text,
                    tagId: tagId,
                    appPath: sourcePath,
                    appName: "CLI Bridge AI"
                )
                DeckDataStore.shared.insertItem(item) { savedItem in
                    continuation.resume(returning: savedItem)
                }
            }
        }

        return (saved, nil)
    }

    static func resolveTagId(from query: [String: String]) -> Result<Int, CLIBridgeTagError> {
        if let tagIdValue = query["tagId"] ?? query["tag_id"],
           !tagIdValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let tagId = Int(tagIdValue) else {
                return .failure(.invalidTagId)
            }
            return .success(tagId)
        }

        if let tagValue = query["tag"] {
            let trimmed = tagValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .failure(.emptyTag) }
            if let tagId = Int(trimmed) { return .success(tagId) }

            let allTags = DeckTag.systemTags + DeckUserDefaults.userTags
            if let tag = allTags.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return .success(tag.id)
            }
            return .failure(.unknownTag(trimmed))
        }

        return .success(-1)
    }

    static func shouldApplySmartRules(from query: [String: String]) -> Bool {
        if let rawMode = parseBool(query["raw"]) {
            return !rawMode
        }

        let keys = ["rules", "smartRules", "smart_rules", "applyRules", "apply_rules"]
        for key in keys {
            if let value = parseBool(query[key]) {
                return value
            }
        }

        return true
    }

    static func parseBool(_ value: String?) -> Bool? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        switch normalized {
        case "1", "true", "yes", "on":
            return true
        case "0", "false", "no", "off":
            return false
        default:
            return nil
        }
    }

    static func makeTextItem(
        text: String,
        tagId: Int,
        appPath: String = "cli://localhost",
        appName: String = "CLI Bridge"
    ) -> ClipboardItem {
        let previewText = text.count > 250 ? String(text.prefix(250)) : text
        let previewData = previewText.data(using: .utf8)
        let contentLength = text.utf16.count
        let data = text.data(using: .utf8) ?? Data()

        return ClipboardItem(
            pasteboardType: .string,
            data: data,
            previewData: previewData,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: appPath,
            appName: appName,
            searchText: text,
            contentLength: contentLength,
            tagId: tagId
        )
    }
}
