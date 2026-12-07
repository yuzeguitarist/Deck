// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

actor ClipItemThumbnailDecodeGate {
    static let shared = ClipItemThumbnailDecodeGate()

    private struct Waiter {
        let id: UUID
        let priority: TaskPriority
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let limit: Int
    private var available: Int
    private var waiters: [Waiter] = []

    private init() {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let computedLimit = max(1, min(2, max(1, cores / 2)))
        limit = computedLimit
        available = computedLimit
    }

    func acquire(priority: TaskPriority = .utility) async -> Bool {
        if Task.isCancelled { return false }
        if available > 0 {
            available -= 1
            return true
        }

        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let nextLowerPriority = waiters.firstIndex { $0.priority < priority } ?? waiters.endIndex
                waiters.insert(Waiter(id: id, priority: priority, continuation: continuation), at: nextLowerPriority)
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    func release() {
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            waiter.continuation.resume(returning: true)
            return
        }
        available = min(available + 1, limit)
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }
}
