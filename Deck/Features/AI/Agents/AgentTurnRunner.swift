// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Runs a chat's turn on an agent session: picks the session, sends the turn, carries the agent's
// text and Deck's tool calls into the chat's stream, and says why a turn ended without an answer.

import Foundation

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
                try await run(lease, text: text, pictures: turn.pictures(isNew: lease.isNew))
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
    func run(_ lease: AgentSessionPool.Lease, text: String, pictures: [AgentPicture] = []) async throws -> AgentTurnEnd {
        let bridge = AgentToolBridge.shared
        await bridge.beginTurn(key: lease.key, context: toolContext) { [weak self] call in
            self?.toolCalled(call)
        }
        var request = request
        request.text = text
        request.pictures = pictures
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
