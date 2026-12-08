// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The tools a model calls at once. Those that only read begin as soon as their call is written, while
/// the model still writes the next one. After a call that changes something the rest wait for it.
final class AIToolRound: @unchecked Sendable {
    /// The round of the current task.
    @TaskLocal static var current: AIToolRound?

    private let lock = NSLock()
    private var begun: [String: Task<AIToolExecutionResult, Never>] = [:]
    private var mayBegin = true

    /// The model has written this call.
    func written(_ call: AIToolCall) {
        let reads = AIToolService.shared.runsConcurrently(call.tool)
        lock.withLock {
            mayBegin = mayBegin && reads
            guard mayBegin, begun[call.id] == nil else { return }
            begun[call.id] = Task { await AIToolService.shared.execute(call) }
        }
    }

    /// Awaits the result of a call that was started early; nil for others.
    func result(of call: AIToolCall) async -> AIToolExecutionResult? {
        let task = lock.withLock { begun[call.id] }
        guard let task else { return nil }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Cancels the calls that were started early.
    func cancel() {
        lock.withLock { begun.values.forEach { $0.cancel() } }
    }
}
