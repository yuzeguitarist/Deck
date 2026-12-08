// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Scripts the AI writes to use several tools in one go. What passes between the tools stays in the
// script; the model gets what it returns.

import Foundation

extension AIToolService {
    static let scriptTool = "run_script"
    /// What one script returns at most.
    private static let scriptLimit = 40_000

    func executeScript(_ call: AIToolCall) async -> AIToolExecutionResult {
        guard let code = text("code", in: call) else { return failed(call, "code is empty") }
        guard let context = currentExecutionContext, !context.isInScript, !isSmartRuleMode else {
            return failed(call, "A script cannot run here.")
        }
        let tools = scriptTools(allowed: context.tools)
        let names = Set(tools.map(\.name))
        let record = AIScriptRecord(call, progress: context.progress)
        var inside = context
        inside.isInScript = true
        inside.progress = nil
        let changes = AgentTurnQueue()
        let input = call.parameters["input"]?.stringValue ?? ""
        let output: AIScriptRunner.Output
        do {
            output = try await withExecutionContext(inside) { [self] in
                try await AIScriptRunner().run(code, input: input, tools: tools.map(\.name), help: Dictionary(tools.map { ($0.name, $0.signature) }) { first, _ in first }) { tool, arguments in
                    guard names.contains(tool) else { return .failure(.init(message: "There is no tools.\(tool).")) }
                    let step = AIToolCall(tool: tool, parameters: arguments)
                    await record.began(step)
                    let result = await self.executeInScript(step, changes: changes)
                    await record.ended(result.toolCall)
                    guard result.failed else { return .success(Self.forScript(result)) }
                    return .failure(.init(message: result.toolCall.result?.objectValue?["error"]?.stringValue ?? result.modelText))
                }
            }
        } catch {
            return failed(record.call, (error as? AIScriptRunner.Failure)?.message ?? error.localizedDescription)
        }
        guard output.error == nil else {
            let log = output.log.isEmpty ? "" : "\n\nWritten before that:\n" + shortened(output.log, to: 4_000)
            return failed(record.call, (output.error ?? "") + log)
        }
        let parts = [output.value ?? "", output.log].filter { !$0.isEmpty }
        var done = record.call
        done.approved = true
        done.result = .string(parts.isEmpty ? "Done. The script returned nothing." : shortened(parts.joined(separator: "\n\n"), to: Self.scriptLimit))
        return AIToolExecutionResult(toolCall: done, outputText: done.resultText ?? "")
    }

    /// Strips fields from a result that only the UI and the model need.
    private nonisolated static func forScript(_ result: AIToolExecutionResult) -> AIJSONValue {
        guard var fields = result.toolCall.result?.objectValue else { return result.toolCall.result ?? .string(result.outputText) }
        for name in ["ok", "used_mode", "note"] { fields[name] = nil }
        return .object(fields)
    }

    /// Tools that only read run side by side, those that change something one after another.
    private func executeInScript(_ step: AIToolCall, changes: AgentTurnQueue) async -> AIToolExecutionResult {
        if runsConcurrently(step.tool) { return await execute(step) }
        return (try? await changes.run { await self.execute(step) }) ?? failed(step, "The script was stopped.")
    }

    private func shortened(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return "\(text.prefix(limit))\n[Cut here: \(text.count - limit) more characters. Return less, or save the whole with tools.write_clipboard.]"
    }
}

/// A script as the person sees it while it runs: which tools it has called, and how that went.
@MainActor
private final class AIScriptRecord {
    private(set) var call: AIToolCall
    private let progress: (@Sendable (AIToolCall) -> Void)?
    /// Limits the number of steps that are kept for display.
    private static let mostSteps = 60

    init(_ call: AIToolCall, progress: (@Sendable (AIToolCall) -> Void)?) {
        self.call = call
        self.call.steps = []
        self.progress = progress
    }

    func began(_ step: AIToolCall) {
        guard (call.steps?.count ?? 0) < Self.mostSteps else { return }
        call.steps?.append(short(step))
        progress?(call)
    }

    func ended(_ step: AIToolCall) {
        guard let index = call.steps?.firstIndex(where: { $0.id == step.id }) else { return }
        call.steps?[index] = short(step)
        progress?(call)
    }

    /// Reduces a step to what the UI shows, because steps are saved with the chat.
    private func short(_ step: AIToolCall) -> AIToolCall {
        var step = step
        step.parameters = step.parameters.mapValues { value in
            switch value {
            case .string(let text): return .string(String(text.prefix(160)))
            case .array(let values): return .array(values.prefix(3).map { $0.stringValue.map { .string(String($0.prefix(160))) } ?? $0 })
            default: return value
            }
        }
        step.result = step.result.map { .object(($0.objectValue ?? [:]).filter { ["ok", "count", "error", "denied"].contains($0.key) }) }
        return step
    }
}
