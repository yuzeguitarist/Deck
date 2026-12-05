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
            format: NSLocalizedString("没有找到 %@。请先在终端里安装。", comment: "AI: command-line tool missing"),
            tool.displayName
        )
        let toolContext = AIToolService.currentExecutionContext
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
                    toolContext: toolContext,
                    continuation: continuation
                )
                if let conversation = context?.conversationID {
                    try await runner.chatTurn(conversation: conversation, turn: turn, tools: tools, makeLaunch: makeLaunch)
                } else {
                    defer { if tool == .cursor { CursorWorkspace.remove(folderID) } }
                    _ = try await AgentSessionPool.shared.oneOff(tool: tool, tools: tools, makeLaunch: makeLaunch) { lease in
                        try await runner.run(lease, text: turn.text(isNew: true, context: turn.turnContext))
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

    /// Starts the agent before a new chat's first message, so that message does not wait for it.
    /// Cursor is left out: each Cursor chat runs in a folder named after the chat.
    func prepareForNewChat(standingInstructions: String, tools: [AIToolDefinition]) {
        guard tool != .cursor, isConfigured else { return }
        let tool = tool
        let model = Self.launchModel(tool: tool, model: currentModel, effort: currentEffort)
        let effort = tool == .claudeCode ? currentEffort : ""
        let hasTools = !tools.isEmpty && AgentToolBridge.isAvailable
        let instructions = AgentChatTurn.instructions(standing: standingInstructions, tool: tool, hasTools: hasTools)
        Task.detached(priority: .utility) {
            guard let executable = await AgentCLI.locate(tool) else { return }
            let environment = await AgentCLI.environment()
            let makeLaunch: AgentSessionPool.LaunchMaker = { resume, key, persistent in
                AgentLaunch(
                    tool: tool,
                    executable: executable,
                    environment: environment,
                    workspace: Self.workspace(for: tool, id: UUID()),
                    tools: hasTools ? AgentToolBridge.access(key: key, tools: tools) : nil,
                    instructions: instructions,
                    model: model,
                    effort: effort,
                    resume: resume,
                    persistent: persistent
                )
            }
            await AgentSessionPool.shared.prepareSpare(tool: tool, tools: tools, model: model, effort: effort, makeLaunch: makeLaunch)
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

/// One turn of a chat, taken apart for an agent session: Deck's standing instructions, the context
/// of this turn, the conversation before it, and the new message.
nonisolated struct AgentChatTurn: Sendable {
    let instructions: String
    let turnContext: String?
    let history: [AgentHistoryEntry]
    /// Fingerprints of the user messages before the new one.
    let earlier: [String]
    let message: String
    let messageFingerprint: String
    private let tool: AgentCLITool

    init(messages: [AIMessage], context: AIProviderCallContext?, tool: AgentCLITool, hasTools: Bool) {
        self.tool = tool
        let systemText = messages.filter { $0.role == .system }.map(\.content.text).joined(separator: "\n\n")
        let conversation = messages.filter { $0.role != .system }
        let lastUser = conversation.lastIndex { $0.role == .user }
        var history: [AgentHistoryEntry] = []
        var earlier: [String] = []
        for (index, message) in conversation.enumerated() where index != lastUser {
            switch message.role {
            case .user:
                let text = message.serializedTextForProvider()
                earlier.append(AgentSessionLedger.fingerprint(text))
                history.append(AgentHistoryEntry(role: .user, text: text))
            case .assistant:
                let text = AIHiddenTagFilter.strip(message.content.text)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    history.append(AgentHistoryEntry(role: .assistant, text: text))
                }
            case .system, .tool:
                break
            }
        }
        let message = lastUser.map { conversation[$0].serializedTextForProvider() } ?? ""
        self.history = history
        self.earlier = earlier
        self.message = message
        messageFingerprint = AgentSessionLedger.fingerprint(message)

        instructions = Self.instructions(standing: context?.standingInstructions ?? systemText, tool: tool, hasTools: hasTools)
        turnContext = context?.standingInstructions == nil ? nil : context?.turnContext
    }

    /// Deck's standing instructions, with how the agent names Deck's tools when it has them.
    static func instructions(standing: String, tool: AgentCLITool, hasTools: Bool) -> String {
        hasTools ? standing + "\n\n" + toolNote(for: tool) : standing
    }

    /// The turn's text: a new session also gets the conversation so far, and Deck's instructions
    /// when its agent takes no system prompt.
    func text(isNew: Bool, context: String?) -> String {
        AgentTurnText(
            instructions: isNew && tool == .cursor ? instructions : nil,
            history: isNew ? history : [],
            context: context,
            message: message,
            limit: tool.messageLimit
        ).text
    }

    /// How each agent names Deck's tools; models that call a tool by its bare name are told it does not exist.
    private static func toolNote(for tool: AgentCLITool) -> String {
        let server = AgentToolBridge.serverName
        switch tool {
        case .claudeCode:
            return "Deck's tools are the tools of the MCP server named \(server). Call them by their full names, mcp__\(server)__ followed by the tool name, for example mcp__\(server)__search_clipboard."
        case .antigravity:
            return "Deck's tools are the tools of the MCP server named \(server). Call them by their full names, mcp_\(server)_ followed by the tool name, for example mcp_\(server)_search_clipboard."
        case .cursor:
            return "Deck's tools are the tools of the MCP server named \(server)."
        }
    }
}

/// Runs a turn on a session and turns what the agent reports into the chat's stream.
nonisolated final class AgentTurnRunner: @unchecked Sendable {
    private let tool: AgentCLITool
    private let request: AgentTurnRequest
    private let toolContext: AIToolExecutionContext?
    private let continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    private let lock = NSLock()
    private var visible = ""
    private var hidden = AIHiddenTagFilter()
    private var executed: [AIToolCall] = []

    init(tool: AgentCLITool, request: AgentTurnRequest, toolContext: AIToolExecutionContext?, continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) {
        self.tool = tool
        self.request = request
        self.toolContext = toolContext
        self.continuation = continuation
    }

    /// A turn of the chat `conversation`, starting a new session when the saved one cannot continue.
    func chatTurn(conversation: UUID, turn: AgentChatTurn, tools: [AIToolDefinition], makeLaunch: @escaping AgentSessionPool.LaunchMaker) async throws {
        let pool = AgentSessionPool.shared
        for attempt in 0..<2 {
            let lease = try await pool.lease(conversation: conversation, tool: tool, earlier: turn.earlier, tools: tools, makeLaunch: makeLaunch)
            let context: String?
            if let turnContext = turn.turnContext {
                context = lease.isNew ? turnContext : await pool.contextToSend(conversation: conversation, context: turnContext)
            } else {
                context = nil
            }
            let text = turn.text(isNew: lease.isNew, context: context)
            await pool.sending(lease, conversation: conversation, userMessage: turn.messageFingerprint, context: context)
            do {
                try await run(lease, text: text)
                await pool.finished(lease, conversation: conversation)
                return
            } catch AgentSessionError.cannotResume where attempt == 0 {
                await pool.discard(lease, conversation: conversation)
            } catch let error as AgentSessionError {
                // The agent may not have the turn: the next one starts a new session with the whole chat.
                await pool.discard(lease, conversation: conversation)
                throw error
            } catch {
                await pool.finished(lease, conversation: conversation)
                throw error
            }
        }
    }

    /// Runs one turn on `lease`'s session.
    @discardableResult
    func run(_ lease: AgentSessionPool.Lease, text: String) async throws -> AgentTurnEnd {
        let bridge = AgentToolBridge.shared
        await bridge.beginTurn(key: lease.key, context: toolContext) { [weak self] call in
            self?.toolCalled(call)
        }
        var request = request
        request.text = text
        let session = lease.session
        do {
            let end = try await withTaskCancellationHandler {
                try await session.run(request) { [weak self] event in
                    self?.handle(event)
                }
            } onCancel: {
                Task { await session.cancelTurn() }
            }
            await bridge.endTurn(key: lease.key)
            switch end {
            case .completed:
                return end
            case .cancelled:
                throw AIProviderError.cancelled
            case .failed(let reason):
                throw AgentAnswerFailure(reason: reason)
            }
        } catch let error as AgentSessionError {
            await bridge.endTurn(key: lease.key)
            if case .signedOut = error {
                let provider = tool.provider
                await MainActor.run { AIAccountStore.shared.refresh(provider) }
            }
            throw error
        } catch {
            await bridge.endTurn(key: lease.key)
            throw error
        }
    }

    /// What was shown, and the Deck tools that ran, as the turn's answer. Text held back in case
    /// it began a hidden block is shown first.
    func answer() -> AIMessage {
        let (tail, message) = lock.withLock { () -> (String, AIMessage) in
            let tail = hidden.finish()
            visible += tail
            let text = visible.trimmingCharacters(in: .whitespacesAndNewlines)
            return (tail, AIMessage.assistant(text: text, format: .markdown, toolCalls: executed.isEmpty ? nil : executed))
        }
        if !tail.isEmpty { continuation.yield(.textDelta(tail)) }
        return message
    }

    private func handle(_ event: AgentEvent) {
        switch event {
        case .text(let text):
            let shown = lock.withLock { () -> String in
                let shown = hidden.consume(text)
                visible += shown
                return shown
            }
            if !shown.isEmpty { continuation.yield(.textDelta(shown)) }
        case .planUsage(let usage):
            let provider = tool.provider
            Task { @MainActor in AIAccountStore.shared.record(usage, for: provider) }
        case .toolStarted, .contextUsage, .turnEnded:
            break
        }
    }

    private func toolCalled(_ call: AIToolCall) {
        lock.withLock { executed.append(call) }
        continuation.yield(.toolCall(call))
    }
}

/// A turn the agent ended without an answer, with its reason in words.
nonisolated struct AgentAnswerFailure: LocalizedError {
    let reason: String

    var errorDescription: String? {
        switch reason {
        case "max_tokens":
            return NSLocalizedString("回答超出了模型的长度上限。", comment: "AI agent: the answer reached the model's output limit")
        case "max_turn_requests", "error_max_turns":
            return NSLocalizedString("回答用了太多步骤，已停止。", comment: "AI agent: the turn took too many steps")
        case "refusal":
            return NSLocalizedString("模型拒绝回答这个请求。", comment: "AI agent: the model refused")
        default:
            return reason
        }
    }
}
