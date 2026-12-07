// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckClipConnection {
    /// Calls from the MCP server an AI chat's agent started, to list and run Deck's tools for that chat.
    func dispatchAgentCommand(id: String, cmd: String, args: [String: Any]) {
        guard let key = nonEmpty(args["session"] as? String) else {
            sendError(id: id, code: "BAD_REQUEST", message: "session is required")
            return
        }
        switch cmd {
        case "ai.agent.tools":
            Task {
                guard let tools = await AgentToolBridge.shared.tools(key: key, peer: self.pid) else {
                    self.sendError(id: id, code: "UNKNOWN_SESSION", message: "This Deck chat has ended.")
                    return
                }
                let listed = tools.map { tool -> [String: Any] in
                    ["name": tool.name, "description": tool.description, "inputSchema": tool.inputSchema.foundationObject]
                }
                self.sendOk(id: id, data: ["tools": listed])
            }
        case "ai.agent.call":
            guard let name = nonEmpty(args["name"] as? String) else {
                sendError(id: id, code: "BAD_REQUEST", message: "name is required")
                return
            }
            let arguments = (args["arguments"] as? [String: Any] ?? [:]).mapValues(AIJSONValue.from(any:))
            Task {
                let result = await AgentToolBridge.shared.call(key: key, name: name, arguments: arguments, peer: self.pid)
                self.sendOk(id: id, data: ["text": result.text, "isError": result.isError])
            }
        default:
            sendError(id: id, code: "UNKNOWN_COMMAND", message: cmd)
        }
    }

    // MARK: - AI Handlers

    func handleAIRun(id: String, args: [String: Any]) async {
        guard let prompt = nonEmpty(args["prompt"] as? String) else {
            sendError(
                id: id,
                code: "BAD_REQUEST",
                message: NSLocalizedString("prompt cannot be empty", comment: "DeckClip socket bad request: prompt required")
            )
            return
        }

        let text = nonEmpty(args["text"] as? String)
        var userMessage = "External request prompt:\n\(prompt)"
        if let t = text {
            userMessage += "\n\nInput text:\n\(t)"
        }
        userMessage += "\n\nPlease return the final actionable result directly."

        do {
            let result = try await executeAI(userText: userMessage)
            var data: [String: Any] = [
                "text": result.text,
                "conversation_id": result.conversationId
            ]

            if (args["save"] as? Bool) == true, !result.text.isEmpty {
                let tagId = resolveTagId(from: args)
                await MainActor.run {
                    let item = ClipboardItem.makeFromCLI(
                        text: result.text,
                        tagId: tagId,
                        appName: "DeckClip AI"
                    )
                    DeckDataStore.shared.insertItem(item)
                }
                data["saved"] = true
            }

            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "AI_ERROR", message: error.localizedDescription)
        }
    }

    func handleAISearch(id: String, args: [String: Any]) async {
        guard let query = nonEmpty(args["query"] as? String) else {
            sendError(
                id: id,
                code: "BAD_REQUEST",
                message: NSLocalizedString("query cannot be empty", comment: "DeckClip socket bad request: query required")
            )
            return
        }

        let mode = nonEmpty(args["mode"] as? String) ?? "auto"
        let limit = min(max((args["limit"] as? Int) ?? 10, 1), 50)

        let userMessage = """
        External request prompt:
        Search the clipboard history.

        Complete one clipboard search and follow these rules strictly:
        1. You must call the search_clipboard tool.
        2. Use fixed tool parameters: query=\(query), mode=\(mode), limit=\(limit).
        3. Output a short conclusion first, then list key item_id values.
        """

        do {
            let result = try await executeAI(userText: userMessage)
            sendOk(id: id, data: [
                "text": result.text,
                "conversation_id": result.conversationId
            ])
        } catch {
            sendError(id: id, code: "AI_ERROR", message: error.localizedDescription)
        }
    }

    func handleAITransform(id: String, args: [String: Any]) async {
        guard let prompt = nonEmpty(args["prompt"] as? String) else {
            sendError(
                id: id,
                code: "BAD_REQUEST",
                message: NSLocalizedString("prompt cannot be empty", comment: "DeckClip socket bad request: prompt required")
            )
            return
        }
        guard let text = nonEmpty(args["text"] as? String) else {
            sendError(
                id: id,
                code: "BAD_REQUEST",
                message: NSLocalizedString("text cannot be empty", comment: "DeckClip socket bad request: text required")
            )
            return
        }

        let userMessage = """
        External request prompt:
        \(prompt)

        Text to process:
        \(text)

        Please produce the final transformed output based on the content above.
        """

        do {
            let result = try await executeAI(userText: userMessage)
            sendOk(id: id, data: [
                "text": result.text,
                "conversation_id": result.conversationId
            ])
        } catch {
            sendError(id: id, code: "AI_ERROR", message: error.localizedDescription)
        }
    }

    // MARK: - Login Handlers

    @MainActor
    func handleLoginStatus(id: String) {
        let data = DeckClipAIConfigurationService.shared.statusPayload()
        sendOk(id: id, data: data)
    }

    @MainActor
    func handleLoginClear(id: String, provider: String) {
        do {
            let data = try DeckClipAIConfigurationService.shared.clear(providerID: provider)
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    func handleLoginChatGPTCancel(id: String) {
        let data = DeckClipAIConfigurationService.shared.cancelChatGPTLogin()
        sendOk(id: id, data: data)
    }

    @MainActor
    func handleLoginChatGPTStart(id: String) async {
        do {
            let data = try await DeckClipAIConfigurationService.shared.startChatGPTLogin()
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    func handleLoginChatGPTWait(id: String) async {
        do {
            let data = try await DeckClipAIConfigurationService.shared.waitForChatGPTLogin()
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    func handleLoginOpenAIConfigure(id: String, baseURL: String, model: String, apiKey: String) {
        do {
            let data = try DeckClipAIConfigurationService.shared.configureOpenAI(
                baseURL: baseURL,
                model: model,
                apiKey: apiKey
            )
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    func handleLoginAnthropicConfigure(id: String, baseURL: String, model: String, apiKey: String) {
        do {
            let data = try DeckClipAIConfigurationService.shared.configureAnthropic(
                baseURL: baseURL,
                model: model,
                apiKey: apiKey
            )
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    func handleLoginOllamaConfigure(id: String, baseURL: String, model: String) {
        do {
            let data = try DeckClipAIConfigurationService.shared.configureOllama(
                baseURL: baseURL,
                model: model
            )
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    // MARK: - AI Execution

    private struct AIResult {
        let text: String
        let conversationId: String
    }

    private func executeAI(userText: String) async throws -> AIResult {
        let (conversation, stream) = try await AIService.shared.sendUserMessage(
            text: userText,
            attachment: nil,
            in: nil
        )

        var streamedText = ""
        var doneMessage: AIMessage?

        for try await event in stream {
            switch event {
            case .textDelta(let delta):
                streamedText.append(delta)
            case .done(let message):
                doneMessage = message
            default:
                continue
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

        return AIResult(text: finalText, conversationId: conversation.id.uuidString)
    }
}
