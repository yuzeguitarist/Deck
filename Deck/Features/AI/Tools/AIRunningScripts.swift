// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The scripts of an answer that have not ended. When the person stops the answer, the model has to know
/// later what they had already done.
nonisolated final class AIRunningScripts: @unchecked Sendable {
    private let lock = NSLock()
    private var running: [AIToolCall] = []

    func note(_ call: AIToolCall) {
        guard call.steps != nil else { return }
        lock.withLock {
            running.removeAll { $0.id == call.id }
            running.append(call)
        }
    }

    /// Those that had called tools, as calls that ended there. `ended` are the ids of the others.
    func stopped(except ended: Set<String>) -> [AIToolCall] {
        lock.withLock { running }.filter { !ended.contains($0.id) }.compactMap { script in
            let steps = script.steps ?? []
            guard !steps.isEmpty else { return nil }
            let times = Dictionary(grouping: steps) { $0.tool + ($0.result?.objectValue?["ok"] == .bool(true) ? "" : " (not finished)") }
            let done = times.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value.count)" }.joined(separator: ", ")
            var script = script
            script.result = .object([
                "ok": .bool(false), "stopped": .bool(true),
                "error": .string("The person stopped this script. It had called \(done). What it changed stays changed.")
            ])
            return script
        }
    }
}
