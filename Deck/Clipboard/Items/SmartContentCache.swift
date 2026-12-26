// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.
// Thread-safe cache of smart-content analysis; analysis runs on a background thread.

import Foundation
import os

struct CachedAnalysis: Sendable {
    let analysis: SmartTextService.DetectionResult
    let isMarkdown: Bool
    let containsLaTeX: Bool
    let calculationResult: SmartTextService.CalculationResult?
}

/// The cache key binds to a content snapshot, not just uniqueId.
/// searchText can be updated by the OCR / rules / title pipeline, and the instant-compute toggle also changes results.
nonisolated private struct AnalysisCacheKey: Hashable, Sendable {
    let uniqueId: String
    let searchTextVersion: UInt64
    let itemType: ClipItemType
    let instantCalculationEnabled: Bool
    let maxAnalysisLength: Int
}

nonisolated private struct AnalysisInput: Sendable {
    let cacheKey: AnalysisCacheKey
    /// Never loads a deferred long text; samples come out identical either way.
    let text: AnalysisTextSource
}

/// Thread-safe smart-content cache.
/// All analysis runs in the actor's background context and never blocks the main thread.
actor SmartContentCache {
    static let shared = SmartContentCache()

    private var cache: [AnalysisCacheKey: CachedAnalysis] = [:]
    /// In-flight analysis tasks keyed by exact input snapshot to deduplicate concurrent work.
    private var inflightTasks: [AnalysisCacheKey: Task<CachedAnalysis, Never>] = [:]
    private let maxConcurrentAnalyses: Int
    private var availableAnalysisSlots: Int
    private struct AnalysisWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }
    private var analysisWaiters: [AnalysisWaiter] = []
    private final class LRUNode {
        let key: AnalysisCacheKey
        weak var prev: LRUNode?
        var next: LRUNode?

        init(key: AnalysisCacheKey) {
            self.key = key
        }
    }

    private var lruNodes: [AnalysisCacheKey: LRUNode] = [:]
    /// Oldest
    private var lruHead: LRUNode?
    /// Newest
    private var lruTail: LRUNode?
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private let maxCacheSize = 500
    /// What was found lately, for views that cannot wait for the actor.
    private nonisolated let recent = OSAllocatedUnfairLock<[AnalysisCacheKey: CachedAnalysis]>(initialState: [:])

    private init() {
        let limit = Self.computeMaxConcurrentAnalyses()
        maxConcurrentAnalyses = limit
        availableAnalysisSlots = limit
        Task { await startMemoryPressureMonitoring() }
    }

    private func startMemoryPressureMonitoring() {
        let queue = DispatchQueue.global(qos: .utility)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
        source.setEventHandler(handler: Self.makeMemoryPressureEventHandler(for: self, source: source))
        source.resume()
        memoryPressureSource = source
    }

    private nonisolated static func makeMemoryPressureEventHandler(
        for cache: SmartContentCache,
        source: DispatchSourceMemoryPressure
    ) -> () -> Void {
        { [weak cache, weak source] in
            guard let cache else { return }
            let event = source?.data ?? []
            let isCritical = event.contains(.critical)
            let isWarning = event.contains(.warning)
            Task { await cache.handleMemoryPressure(isCritical: isCritical, isWarning: isWarning) }
        }
    }

    private func handleMemoryPressure(isCritical: Bool, isWarning: Bool) {
        if isCritical {
            clearAll()
            return
        }

        guard isWarning else { return }

        // Warning: evict oldest half (at least 1)
        let removeCount = max(cache.count / 2, 1)
        evictOldest(count: removeCount)
    }

    private static func computeMaxConcurrentAnalyses() -> Int {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        // DataDetector / regex-heavy smart analysis can allocate aggressively when many cards
        // appear at once. Keep UI badges opportunistic and cap concurrent work to reduce peak
        // memory, fan noise, and contention with the main SwiftUI update loop.
        return max(1, min(2, max(1, cores / 2)))
    }

    private func acquireAnalysisSlot() async -> Bool {
        if Task.isCancelled { return false }
        if availableAnalysisSlots > 0 {
            availableAnalysisSlots -= 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                analysisWaiters.append(AnalysisWaiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        if let index = analysisWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = analysisWaiters.remove(at: index)
            waiter.continuation.resume(returning: false)
        }
    }

    private func releaseAnalysisSlot() {
        if !analysisWaiters.isEmpty {
            let waiter = analysisWaiters.removeFirst()
            waiter.continuation.resume(returning: true)
            return
        }
        availableAnalysisSlots = min(availableAnalysisSlots + 1, maxConcurrentAnalyses)
    }

    private func cancelAllWaiters() {
        let waiters = analysisWaiters
        analysisWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.continuation.resume(returning: false)
        }
        // Running analyses still hold their slots until they finish.
    }

    private func evictOldest(count: Int) {
        guard count > 0 else { return }
        var remaining = count
        while remaining > 0, let node = lruHead {
            removeLRUNode(node)
            lruNodes.removeValue(forKey: node.key)
            cache.removeValue(forKey: node.key)
            remaining -= 1
        }
    }

    private func touch(_ key: AnalysisCacheKey) {
        if let node = lruNodes[key] {
            moveToTail(node)
            return
        }
        let node = LRUNode(key: key)
        lruNodes[key] = node
        appendToTail(node)
    }

    private func appendToTail(_ node: LRUNode) {
        if let tail = lruTail {
            tail.next = node
            node.prev = tail
            lruTail = node
        } else {
            lruHead = node
            lruTail = node
        }
    }

    private func moveToTail(_ node: LRUNode) {
        if node === lruTail { return }

        removeLRUNode(node)
        appendToTail(node)
    }

    private func removeLRUNode(_ node: LRUNode) {
        let prev = node.prev
        let next = node.next

        if let prev {
            prev.next = next
        } else {
            lruHead = next
        }

        if let next {
            next.prev = prev
        } else {
            lruTail = prev
        }

        node.prev = nil
        node.next = nil
    }

    @MainActor private static func input(for item: ClipboardItem) -> AnalysisInput {
        AnalysisInput(
            cacheKey: AnalysisCacheKey(
                uniqueId: item.uniqueId,
                searchTextVersion: item.searchTextVersion,
                itemType: item.itemType,
                instantCalculationEnabled: DeckUserDefaults.instantCalculation,
                maxAnalysisLength: Const.maxSmartAnalysisLength
            ),
            text: item.analysisTextSource
        )
    }

    /// The analysis at once, for a preview that would otherwise show the plain text first. Cards in sight have
    /// asked for it before. The rows of the vertical list have not: there it is made here, once for each clip.
    @MainActor static func immediateAnalysis(for item: ClipboardItem) -> CachedAnalysis {
        let input = input(for: item)
        if let known = shared.recent.withLock({ $0[input.cacheKey] }) { return known }
        let made = analyze(input)
        shared.remember(made, forKey: input.cacheKey)
        return made
    }

    private nonisolated func remember(_ analysis: CachedAnalysis, forKey key: AnalysisCacheKey) {
        recent.withLock { known in
            if known.count >= 200 { known.removeAll(keepingCapacity: true) }
            known[key] = analysis
        }
    }

    private nonisolated static func analyze(_ input: AnalysisInput) -> CachedAnalysis {
        let key = input.cacheKey
        let isText = key.itemType == .text || key.itemType == .richText || key.itemType == .code
        let smartContent = SmartTextService.shared.analyzeForSmartContent(input.text.sample(maxLength: key.maxAnalysisLength))
        return CachedAnalysis(
            analysis: smartContent.analysis,
            isMarkdown: smartContent.isMarkdown,
            containsLaTeX: isText && LaTeXPreviewRenderer.containsLaTeX(input.text.sample(maxLength: LaTeXPreviewRenderer.detectionSampleLimit)),
            calculationResult: key.instantCalculationEnabled && (key.itemType == .text || key.itemType == .code)
                ? SmartTextService.shared.detectAndCalculate(input.text.prefix(256)) : nil
        )
    }

    func analysis(for item: ClipboardItem) async -> CachedAnalysis {
        // Extract data on the MainActor (cheap).
        let input = await MainActor.run { Self.input(for: item) }

        let cacheKey = input.cacheKey
        if let cached = cache[cacheKey] {
            touch(cacheKey)
            return cached
        }

        // Coalesce concurrent requests: one computation per input snapshot, so a changed searchText or instant-compute toggle never returns a stale result.
        if let task = inflightTasks[cacheKey] {
            return await task.value
        }

        // Run the CPU-heavy analysis in the actor's background context.
        // SmartTextService is thread-safe (uses NSLock).
        let task = Task.detached(priority: .userInitiated) { () -> CachedAnalysis in
            let acquiredSlot = await SmartContentCache.shared.acquireAnalysisSlot()
            guard acquiredSlot else {
                let empty = SmartTextService.DetectionResult(
                    emails: [],
                    urls: [],
                    phones: [],
                    codeLanguage: nil,
                    ipAddresses: [],
                    hashtags: [],
                    mentions: [],
                    jwt: nil
                )
                return CachedAnalysis(analysis: empty, isMarkdown: false, containsLaTeX: false, calculationResult: nil)
            }
            defer { Task { await SmartContentCache.shared.releaseAnalysisSlot() } }
            if Task.isCancelled {
                let empty = SmartTextService.DetectionResult(
                    emails: [],
                    urls: [],
                    phones: [],
                    codeLanguage: nil,
                    ipAddresses: [],
                    hashtags: [],
                    mentions: [],
                    jwt: nil
                )
                return CachedAnalysis(analysis: empty, isMarkdown: false, containsLaTeX: false, calculationResult: nil)
            }

            return Self.analyze(input)
        }

        inflightTasks[cacheKey] = task
        let computed = await task.value
        // Invalidation can remove this task and start a replacement while we wait.
        guard inflightTasks[cacheKey] == task else { return computed }
        inflightTasks.removeValue(forKey: cacheKey)
        return cacheResult(computed, forKey: cacheKey)
    }

    private func cacheResult(_ cached: CachedAnalysis, forKey key: AnalysisCacheKey) -> CachedAnalysis {
        // May already be cached by another task while we were waiting.
        if let existing = cache[key] {
            touch(key)
            return existing
        }

        if cache.count >= maxCacheSize {
            // LRU eviction: remove oldest 20% (at least 1)
            evictOldest(count: max(maxCacheSize / 5, 1))
        }
        cache[key] = cached
        touch(key)
        remember(cached, forKey: key)

        return cached
    }

    func invalidate(id: String) {
        recent.withLock { known in known = known.filter { $0.key.uniqueId != id } }
        let keys = Set(cache.keys.filter { $0.uniqueId == id })
            .union(lruNodes.keys.filter { $0.uniqueId == id })
            .union(inflightTasks.keys.filter { $0.uniqueId == id })
        for key in keys {
            cache.removeValue(forKey: key)
            if let node = lruNodes.removeValue(forKey: key) {
                removeLRUNode(node)
            }
            if let task = inflightTasks.removeValue(forKey: key) {
                task.cancel()
            }
        }
    }

    func clearAll() {
        recent.withLock { $0.removeAll() }
        inflightTasks.values.forEach { $0.cancel() }
        inflightTasks.removeAll()
        cache.removeAll()
        lruNodes.removeAll()
        lruHead = nil
        lruTail = nil
        cancelAllWaiters()
    }

    func hasCached(id: String) -> Bool {
        cache.keys.contains { $0.uniqueId == id }
    }

    func getCached(id: String) -> CachedAnalysis? {
        guard let key = lruNodes.keys.first(where: { $0.uniqueId == id }),
              let cached = cache[key] else {
            return nil
        }
        touch(key)
        return cached
    }
}

struct SmartContentState {
    var analysis: SmartTextService.DetectionResult?
    var isMarkdown: Bool = false
    var containsLaTeX: Bool = false
    var calculationResult: SmartTextService.CalculationResult?
    var isLoading: Bool = false

    var hasSmartContent: Bool {
        guard let analysis = analysis else { return false }
        return !analysis.emails.isEmpty ||
               !analysis.urls.isEmpty ||
               !analysis.phones.isEmpty ||
               !analysis.ipAddresses.isEmpty ||
               analysis.codeLanguage != nil ||
               analysis.jwt != nil ||
               isMarkdown ||
               calculationResult != nil
    }

    var hasOtherSmartContent: Bool {
        guard let analysis = analysis else { return false }
        return !analysis.emails.isEmpty ||
               !analysis.urls.isEmpty ||
               !analysis.phones.isEmpty ||
               !analysis.ipAddresses.isEmpty ||
               analysis.codeLanguage != nil ||
               analysis.jwt != nil ||
               isMarkdown
    }
}
