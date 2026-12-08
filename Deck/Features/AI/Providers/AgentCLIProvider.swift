// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Chat on the user's Claude, Cursor or Google AI plan, through that plan's own command-line agent.
// Each chat keeps a session with its agent, and Deck's tools reach the agent as an MCP server. A
// turn sends only what the session lacks: the new message, Deck's context when it changed, and the
// conversation so far when the session is new.

import Foundation

final class AgentCLIProvider: AIProviderProtocol, @unchecked Sendable {
    static let claude = AgentCLIProvider(tool: .claudeCode)
    static let cursor = AgentCLIProvider(tool: .cursor)
    static let gemini = AgentCLIProvider(tool: .antigravity)

    let tool: AgentCLITool
    private let requests = AIProviderRequests()

    private init(tool: AgentCLITool) {
        self.tool = tool
    }

    var providerType: AIProviderType { tool.provider }
    var name: String { tool.provider.displayName }

    var currentModel: String {
        AIProviderConfiguration.fromUserDefaults().model(for: providerType)
    }

    private var currentEffort: String {
        AIProviderConfiguration.fromUserDefaults().effort(for: providerType)
    }

    var contextWindowSize: Int {
        let model = currentModel
        return AIModelCatalogCache.models(for: providerType).first { $0.id == model }?.contextWindow ?? 200_000
    }

    var isConfigured: Bool {
        AIAccountStore.shared.isUsable(providerType)
    }

    /// The agent keeps the conversation and compacts it itself.
    var managesOwnContext: Bool { true }

    func sendMessage(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        stream: Bool,
        context: AIProviderCallContext?
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let turn = AgentChatTurn(messages: messages, context: context, tool: tool, hasTools: !tools.isEmpty && AgentToolBridge.isAvailable)
        let tool = tool
        let model = Self.launchModel(tool: tool, model: currentModel, effort: currentEffort)
        let effort = tool == .claudeCode ? currentEffort : ""
        let missing = String(
            format: NSLocalizedString("未安装“%@”。请在 AI 设置中安装，然后重试。", comment: "AI: command-line tool missing"),
            tool.displayName
        )
        // A request outside any chat gets a folder of its own where the agent needs one.
        let folderID = context?.conversationID ?? UUID()
        return requests.stream { continuation in
            do {
                guard let executable = await AgentCLI.locate(tool) else {
                    throw AIProviderError.notConfigured(missing)
                }
                let environment = await AgentCLI.environment()
                let makeLaunch: AgentSessionPool.LaunchMaker = { resume, key, persistent in
                    AgentLaunch(
                        tool: tool,
                        executable: executable,
                        environment: environment,
                        workspace: Self.workspace(for: tool, id: folderID),
                        tools: tools.isEmpty ? nil : AgentToolBridge.access(key: key, tools: tools),
                        instructions: turn.instructions,
                        model: model,
                        effort: effort,
                        resume: resume,
                        persistent: persistent
                    )
                }
                let runner = AgentTurnRunner(
                    tool: tool,
                    request: AgentTurnRequest(text: "", model: model, effort: effort),
                    toolContext: AIToolExecutionContextScope.current,
                    continuation: continuation
                )
                if let conversation = context?.conversationID {
                    try await runner.chatTurn(conversation: conversation, turn: turn, tools: tools, makeLaunch: makeLaunch)
                } else {
                    defer { if tool == .cursor { CursorWorkspace.remove(folderID) } }
                    _ = try await AgentSessionPool.shared.oneOff(tool: tool, tools: tools, makeLaunch: makeLaunch) { lease in
                        try await runner.run(lease, text: turn.text(isNew: true, context: turn.turnContext), pictures: turn.pictures(isNew: true))
                    }
                }
                continuation.yield(.done(runner.answer()))
                continuation.finish()
            } catch {
                if Task.isCancelled || (error as? AIProviderError).map(Self.isCancellation) == true {
                    continuation.finish(throwing: AIProviderError.cancelled)
                } else {
                    continuation.yield(.error(error))
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    func cancelCurrentRequest() {
        requests.cancelCurrent()
    }

    /// Starts the agent for a message that is being written in `chat`, nil for a new one, so the message
    /// does not wait for it.
    func prepare(chat: AIConversation?, standingInstructions: String, tools: [AIToolDefinition]) {
        guard isConfigured else { return }
        let tool = tool
        let model = Self.launchModel(tool: tool, model: currentModel, effort: currentEffort)
        let effort = tool == .claudeCode ? currentEffort : ""
        let hasTools = !tools.isEmpty && AgentToolBridge.isAvailable
        let instructions = AgentChatTurn.instructions(standing: standingInstructions, tool: tool, hasTools: hasTools)
        let folderID = chat?.id ?? UUID()
        Task.detached(priority: .userInitiated) {
            guard let executable = await AgentCLI.locate(tool) else { return }
            let environment = await AgentCLI.environment()
            let makeLaunch: AgentSessionPool.LaunchMaker = { resume, key, persistent in
                AgentLaunch(
                    tool: tool,
                    executable: executable,
                    environment: environment,
                    workspace: Self.workspace(for: tool, id: folderID),
                    tools: hasTools ? AgentToolBridge.access(key: key, tools: tools) : nil,
                    instructions: instructions,
                    model: model,
                    effort: effort,
                    resume: resume,
                    persistent: persistent
                )
            }
            let earlier = chat.map { AgentChatTurn.fingerprints(in: AICompactService.messages(forAgent: $0, instructions: "")) } ?? []
            await AgentSessionPool.shared.prepare(
                conversation: chat?.id, tool: tool, earlier: earlier, instructions: instructions, tools: tools,
                model: model, effort: effort, makeLaunch: makeLaunch)
        }
    }

    // MARK: - Helpers

    /// The model as the agent takes it: Antigravity names each effort as a model of its own.
    nonisolated private static func launchModel(tool: AgentCLITool, model: String, effort: String) -> String {
        guard tool == .antigravity, !model.isEmpty else { return model }
        let offered = AIModelCatalogCache.models(for: tool.provider).first { $0.id == model }?.efforts ?? []
        return AIModelCatalog.antigravityModelID(model, effort: effort.isEmpty ? nil : effort, offered: offered)
    }

    /// Cursor keeps the approval of a workspace's MCP server in that workspace, so each Cursor chat
    /// runs in a folder of its own; the other agents share one empty folder.
    nonisolated private static func workspace(for tool: AgentCLITool, id: UUID) -> URL {
        tool == .cursor ? CursorWorkspace.folder(id) : AgentCLI.workspace
    }

    nonisolated private static func isCancellation(_ error: AIProviderError) -> Bool {
        if case .cancelled = error { return true }
        return false
    }
}
