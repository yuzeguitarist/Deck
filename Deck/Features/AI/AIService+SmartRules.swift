// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIService {
    struct SmartRuleSourceSnapshot: Sendable {
        let itemID: Int64
        let uniqueID: String
        let type: String
        let appName: String
        let content: String
        let timestamp: Int64
    }

    struct SmartRuleExecutionResult: Sendable {
        let success: Bool
        let finalText: String
        let toolCalls: [AIToolCall]
        let errorMessage: String?
    }

    func runSmartRuleAutomation(
        prompt: String,
        source: SmartRuleSourceSnapshot
    ) async -> SmartRuleExecutionResult {
        let normalizedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedPrompt.isEmpty else {
            return SmartRuleExecutionResult(
                success: false,
                finalText: "",
                toolCalls: [],
                errorMessage: NSLocalizedString("Prompt 不能为空", comment: "Smart Rule error: prompt cannot be empty")
            )
        }

        let ruleChoice = AIProviderConfiguration.ruleChoice()
        let provider = provider(for: ruleChoice.provider)
        guard provider.isConfigured else {
            return SmartRuleExecutionResult(
                success: false,
                finalText: "",
                toolCalls: [],
                errorMessage: NSLocalizedString("当前提供商未完成配置，请先在 AI 设置中检查。", comment: "Smart Rule error: provider not configured")
            )
        }

        let scopedSource = AIToolScopedSource(
            itemID: source.itemID,
            uniqueID: source.uniqueID,
            type: source.type,
            appName: source.appName,
            content: source.content,
            timestamp: source.timestamp
        )
        let context = AIToolExecutionContext.smartRule(source: scopedSource)
        let tools = toolService.smartRuleToolDefinitions()
        let runtimeContext = skillRuntimeService.runtimeSkillContext(for: normalizedPrompt)
        let baseSmartRuleSystem = makeSmartRuleSystemPrompt(
            for: source,
            providerType: provider.providerType
        )
        let smartRuleSystem = runtimeContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? baseSmartRuleSystem
            : baseSmartRuleSystem + "\n\n" + runtimeContext
        let system = AIMessage.system(smartRuleSystem)
        let user = AIMessage.user(text: makeSmartRuleUserMessage(prompt: normalizedPrompt, source: source))

        do {
            let (finalText, toolCalls) = try await toolService.withExecutionContext(context) {
                let wireContext = AIProviderCallContext(codexSessionID: UUID())
                let stream = AIModelOverride.$current.withValue(ruleChoice) {
                    provider.sendMessage(
                        messages: [system, user],
                        tools: tools,
                        stream: true,
                        context: wireContext
                    )
                }

                var text = ""
                var doneText = ""
                var calls: [AIToolCall] = []
                var seen = Set<String>()

                func appendCall(_ call: AIToolCall) {
                    if seen.insert(call.id).inserted {
                        calls.append(call)
                    }
                }

                for try await event in stream {
                    if Task.isCancelled {
                        throw AIProviderError.cancelled
                    }

                    switch event {
                    case .textDelta(let delta):
                        text.append(contentsOf: delta)
                    case .toolCall(let call):
                        if call.result != nil || call.approved != nil {
                            appendCall(call)
                        } else {
                            try Task.checkCancellation()
                            let execution = await self.toolService.execute(call)
                            appendCall(execution.toolCall)
                        }
                    case .conversationUpdated:
                        continue
                    case .compacting, .compactCompleted:
                        continue
                    case .done(let message):
                        doneText = message.content.text
                        let doneCalls = message.content.toolCalls ?? []
                        for call in doneCalls {
                            appendCall(call)
                        }
                    case .error(let error):
                        throw error
                    }
                }

                let resolvedText: String
                if !doneText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    resolvedText = doneText
                } else {
                    resolvedText = text
                }
                let visibleText = AIHiddenTagFilter.strip(resolvedText)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (visibleText, calls)
            }

            return SmartRuleExecutionResult(
                success: true,
                finalText: finalText,
                toolCalls: toolCalls,
                errorMessage: nil
            )
        } catch {
            return SmartRuleExecutionResult(
                success: false,
                finalText: "",
                toolCalls: [],
                errorMessage: error.localizedDescription
            )
        }
    }

    private func makeSmartRuleSystemPrompt(
        for source: SmartRuleSourceSnapshot,
        providerType: AIProviderType
    ) -> String {
        """
        \(Self.systemPromptCopyrightTopBanner)\(Self.systemPromptCopyrightPreamble)
        You are running inside Deck Smart Rule automation mode.

        Safety and scope rules (must follow):
        1) Root automation mode is enabled for this run. Do not ask for user confirmation.
        2) You may only operate on the single trigger item with item_id=\(source.itemID).
        3) Never modify or delete any other clipboard item.
        4) You cannot create/modify/delete script plugin definitions.
        5) You may run an existing script plugin on this trigger item.
        6) If you need to create new content, use write_clipboard.
        7) Prefer direct execution over explanation. Keep responses concise.

        Tool behavior in this run:
        - search_clipboard is scoped to the trigger item only.
        - delete_clipboard can only delete item_id=\(source.itemID).
        - run_script_transform will be forced to use trigger item content as input.
        - read_skill_detail is read-only and can be used when skill metadata is insufficient.
        - web_search and web_fetch are allowed for real-time facts or reading public URLs; they do not access local files or other clipboard items.

        \(recordBoardPromptSection(for: providerType))
        """
    }

    private func makeSmartRuleUserMessage(
        prompt: String,
        source: SmartRuleSourceSnapshot
    ) -> String {
        """
        This is an automated task triggered by a Smart Rule.

        Rule prompt:
        \(prompt)

        Trigger item:
        - item_id: \(source.itemID)
        - unique_id: \(source.uniqueID)
        - type: \(source.type)
        - app: \(source.appName)
        - timestamp: \(source.timestamp)

        Trigger item content:
        \(source.content)
        """
    }

    static func toolResultText(from call: AIToolCall) -> String? {
        guard let result = call.result else { return nil }
        switch result {
        case .string(let text):
            return text
        case .number(let number):
            return String(number)
        case .bool(let bool):
            return bool ? "true" : "false"
        case .null:
            return "null"
        case .object, .array:
            let object = result.foundationObject
            guard JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object, options: []),
                  let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            return text
        }
    }
}
