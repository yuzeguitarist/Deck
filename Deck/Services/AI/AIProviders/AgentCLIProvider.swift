// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Chat on the user's Claude, Cursor or Google AI plan, through that plan's own command-line tool.
// Each turn runs the tool once with its own tools turned off; Deck's tools are described in the
// prompt, and calls the model writes into its answer are run by Deck and answered in the next turn.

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

    func sendMessage(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        stream: Bool,
        context: AIProviderCallContext?
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let tool = tool
        let model = currentModel
        let effort = currentEffort
        let offeredEfforts = AIModelCatalogCache.models(for: providerType).first { $0.id == model }?.efforts ?? []
        let maxTurns = AIAgentLoopControl.maxToolLoopIterations
        let missingToolMessage = String(
            format: NSLocalizedString("没有找到 %@。请先在终端里安装。", comment: "AI: command-line tool missing"),
            tool.displayName
        )
        return requests.stream { continuation in
            do {
                guard let executable = await AgentCLI.locate(tool) else {
                    throw AIProviderError.notConfigured(missingToolMessage)
                }
                let environment = await AgentCLI.environment()
                let relayTools = tools.map(Self.relayTool)
                var transcript = messages
                var visibleText = ""
                var executed: [AIToolCall] = []

                for _ in 0..<maxTurns {
                    try Task.checkCancellation()
                    let prompt = Self.prompt(from: transcript, tools: relayTools, tool: tool)
                    let answer = try await Self.runOnce(
                        tool: tool,
                        executable: executable,
                        environment: environment,
                        model: model,
                        effort: effort,
                        offeredEfforts: offeredEfforts,
                        prompt: prompt,
                        continuation: continuation
                    )
                    let parts = AgentToolRelay.extract(from: answer)
                    if !parts.visible.isEmpty {
                        visibleText += visibleText.isEmpty ? parts.visible : "\n\n" + parts.visible
                    }
                    guard !parts.calls.isEmpty, !tools.isEmpty else { break }

                    let calls = parts.calls.map { call in
                        AIToolCall(tool: call.name, parameters: AIToolCall.parseOpenAIArguments(call.arguments))
                    }
                    let executions = try await AIToolService.shared.executeBatch(calls) { execution in
                        continuation.yield(.toolCall(execution.toolCall))
                    }
                    executed += executions.map(\.toolCall)
                    transcript.append(.assistant(text: answer, format: .markdown))
                    let results = executions.map { execution in
                        "<deck_tool_result name=\"\(execution.toolCall.tool)\">\n\(execution.outputText)\n</deck_tool_result>"
                    }
                    transcript.append(.user(text: results.joined(separator: "\n")))
                }

                let done = AIMessage.assistant(
                    text: AIHiddenTagFilter.strip(visibleText).trimmingCharacters(in: .whitespacesAndNewlines),
                    format: .markdown,
                    toolCalls: executed.isEmpty ? nil : executed
                )
                continuation.yield(.done(done))
                continuation.finish()
            } catch {
                if Task.isCancelled {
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

    // MARK: - One run of the tool

    nonisolated private struct Prompt {
        var system: String
        var user: String
    }

    nonisolated private static func relayTool(_ definition: AIToolDefinition) -> AgentToolRelay.Tool {
        let schema = definition.openAIToolPayload()
        let parameters = (schema["function"] as? [String: Any])?["parameters"] ?? schema["parameters"] ?? [String: Any]()
        let data = (try? JSONSerialization.data(withJSONObject: parameters, options: [.sortedKeys])) ?? Data("{}".utf8)
        return AgentToolRelay.Tool(
            name: definition.name,
            description: definition.description,
            parameters: String(data: data, encoding: .utf8) ?? "{}"
        )
    }

    /// The conversation as one prompt: the tools are run fresh each turn and keep no session.
    nonisolated private static func prompt(from messages: [AIMessage], tools: [AgentToolRelay.Tool], tool: AgentCLITool) -> Prompt {
        var system: [String] = []
        var turns: [String] = []
        for message in messages {
            switch message.role {
            case .system:
                system.append(message.content.text)
            case .user:
                var text = message.content.text
                for attachment in message.content.attachments {
                    text += "\n\n<attachment>\n\(attachment.fullContent)\n</attachment>"
                }
                turns.append("<user>\n\(text)\n</user>")
            case .assistant:
                guard !message.content.text.isEmpty else { continue }
                turns.append("<assistant>\n\(message.content.text)\n</assistant>")
            case .tool:
                turns.append("<deck_tool_result>\n\(message.content.text)\n</deck_tool_result>")
            }
        }
        let instructions = AgentToolRelay.instructions(for: tools)
        if !instructions.isEmpty { system.append(instructions) }
        let conversation: String
        if turns.count == 1, let only = turns.first {
            conversation = only
        } else {
            conversation = "<conversation>\n" + turns.joined(separator: "\n") + "\n</conversation>\nReply to the last user message."
        }
        let systemText = system.joined(separator: "\n\n")
        if tool == .claudeCode {
            return Prompt(system: systemText, user: conversation)
        }
        // These tools take no system prompt of their own.
        return Prompt(system: "", user: systemText.isEmpty ? conversation : "<instructions>\n\(systemText)\n</instructions>\n\n\(conversation)")
    }

    nonisolated private static func arguments(
        tool: AgentCLITool,
        model: String,
        effort: String,
        offeredEfforts: [String],
        prompt: Prompt
    ) -> [String] {
        switch tool {
        case .claudeCode:
            var arguments = [
                "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                "--tools", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
                "--disable-slash-commands", "--no-session-persistence", "--setting-sources", ""
            ]
            if !model.isEmpty { arguments += ["--model", model] }
            if !effort.isEmpty { arguments += ["--effort", effort] }
            arguments += ["--system-prompt", prompt.system]
            return arguments
        case .cursor:
            var arguments = ["-p", "--output-format", "stream-json", "--stream-partial-output", "--mode", "ask", "--sandbox", "enabled", "--trust"]
            if !model.isEmpty { arguments += ["--model", model] }
            arguments.append(prompt.user)
            return arguments
        case .antigravity:
            var arguments = ["-p", prompt.user, "--output-format", "stream-json", "--mode", "plan", "--disable-slash-commands"]
            if !model.isEmpty {
                arguments += ["--model", AIModelCatalog.antigravityModelID(model, effort: effort.isEmpty ? nil : effort, offered: offeredEfforts)]
            }
            return arguments
        }
    }

    /// Runs the tool once, streams the visible text, and returns the whole answer.
    nonisolated private static func runOnce(
        tool: AgentCLITool,
        executable: URL,
        environment: [String: String],
        model: String,
        effort: String,
        offeredEfforts: [String],
        prompt: Prompt,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments(tool: tool, model: model, effort: effort, offeredEfforts: offeredEfforts, prompt: prompt)
        process.environment = environment
        process.currentDirectoryURL = AgentCLI.workspace
        let output = Pipe()
        let errors = Pipe()
        let input = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input

        let state = AgentCLIRunState(flavor: tool.flavor)
        let errorText = LockedData()
        errors.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { errorText.append(chunk) }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (finished: CheckedContinuation<String, Error>) in
                output.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    let events = chunk.isEmpty ? state.finish() : state.feed(chunk)
                    for event in events {
                        if case .textDelta(let text) = event, !text.isEmpty {
                            continuation.yield(.textDelta(text))
                        }
                    }
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        state.outputClosed()
                        if let result = state.result(processRunning: process.isRunning) {
                            finished.resume(with: result)
                        }
                    }
                }
                process.terminationHandler = { _ in
                    state.processExited(status: process.terminationStatus, errorOutput: String(data: errorText.value, encoding: .utf8) ?? "")
                    if let result = state.result(processRunning: false) {
                        finished.resume(with: result)
                        return
                    }
                    // A helper the tool left running can keep the output open; stop waiting for it.
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                        guard !state.isOutputClosedNow else { return }
                        output.fileHandleForReading.readabilityHandler = nil
                        for event in state.finish() {
                            if case .textDelta(let text) = event, !text.isEmpty {
                                continuation.yield(.textDelta(text))
                            }
                        }
                        state.outputClosed()
                        if let result = state.result(processRunning: false) {
                            finished.resume(with: result)
                        }
                    }
                }
                do {
                    try process.run()
                    if tool == .claudeCode {
                        try input.fileHandleForWriting.write(contentsOf: Data(prompt.user.utf8))
                    }
                    try input.fileHandleForWriting.close()
                } catch {
                    output.fileHandleForReading.readabilityHandler = nil
                    if state.claimResult() {
                        finished.resume(throwing: AIProviderError.network(error))
                    }
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

/// What one run of a tool has said so far; resumed exactly once when both its output and its process have ended.
nonisolated private final class AgentCLIRunState: @unchecked Sendable {
    private let lock = NSLock()
    private var parser: AgentCLIStreamParser
    private var filter = AgentToolCallTextFilter()
    private var hidden = AIHiddenTagFilter()
    private var answer = ""
    private var finalText: String?
    private var failure: String?
    private var exitStatus: Int32?
    private var errorOutput = ""
    private var isOutputClosed = false
    private var resumed = false

    init(flavor: AgentCLIFlavor) {
        parser = AgentCLIStreamParser(flavor: flavor)
    }

    /// The visible deltas in `data`.
    func feed(_ data: Data) -> [AgentCLIEvent] {
        lock.withLock { visible(parser.feed(data)) }
    }

    func finish() -> [AgentCLIEvent] {
        lock.withLock {
            var events = visible(parser.finish())
            let tail = hidden.consume(filter.finish()) + hidden.finish()
            if !tail.isEmpty { events.append(.textDelta(tail)) }
            return events
        }
    }

    private func visible(_ events: [AgentCLIEvent]) -> [AgentCLIEvent] {
        var result: [AgentCLIEvent] = []
        for event in events {
            switch event {
            case .textDelta(let text):
                answer += text
                let shown = hidden.consume(filter.consume(text))
                if !shown.isEmpty { result.append(.textDelta(shown)) }
            case .finished(let text):
                finalText = text
            case .failed(let message):
                failure = message
            }
        }
        return result
    }

    func outputClosed() {
        lock.withLock { isOutputClosed = true }
    }

    var isOutputClosedNow: Bool {
        lock.withLock { isOutputClosed }
    }

    func processExited(status: Int32, errorOutput: String) {
        lock.withLock {
            exitStatus = status
            self.errorOutput = errorOutput
        }
    }

    func claimResult() -> Bool {
        lock.withLock {
            guard !resumed else { return false }
            resumed = true
            return true
        }
    }

    /// The outcome once output has closed and the process has exited; nil before that or after it was taken.
    func result(processRunning: Bool) -> Result<String, Error>? {
        lock.withLock {
            guard !resumed, isOutputClosed, exitStatus != nil || !processRunning else { return nil }
            resumed = true
            if let failure {
                return .failure(AIProviderError.invalidResponse(failure.isEmpty ? errorOutput : failure))
            }
            let text = answer.isEmpty ? (finalText ?? "") : answer
            if text.isEmpty, let exitStatus, exitStatus != 0 {
                let message = errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(AIProviderError.invalidResponse(message.isEmpty ? "exit \(exitStatus)" : message))
            }
            return .success(text)
        }
    }
}
