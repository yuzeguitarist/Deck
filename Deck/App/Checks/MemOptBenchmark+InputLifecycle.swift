// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension MemOptBenchmark {
    @MainActor
    static func checkInputLifecycle(manager: DeckSQLManager) async throws {
        let service = ClipboardService.shared
        let board = service.pasteboard
        guard let defaults = MemOptIsolation.isolatedDefaults, let root = MemOptIsolation.storageRoot,
              board.name != .general, ProcessInfo.processInfo.environment["DECK_MEMOPT_PASTEBOARD"] == board.name.rawValue else {
            throw BenchError("input lifecycle checks require isolated storage, preferences and clipboard")
        }
        defer { board.releaseGlobally() }
        var failures: [String] = []
        func check(_ condition: Bool, _ failure: String) {
            if !condition { failures.append(failure) }
        }

        let rules = SmartRuleService(defaults: defaults)
        check(!rules.rules.isEmpty && rules.rules.allSatisfy { !$0.isEnabled }, "first launch needs disabled example rules")
        for rule in rules.rules { rules.deleteRule(id: rule.id) }
        check(SmartRuleService(defaults: defaults).rules.isEmpty, "deleted Smart Rules returned on reload")

        func save(_ text: String, type: PasteboardType = .string, temporary: Bool = true) async throws -> ClipboardItem {
            let item = ClipboardItem(
                pasteboardType: type, data: Data(text.utf8), previewData: nil, timestamp: 1,
                appPath: "", appName: "", searchText: text, contentLength: text.utf8.count,
                isTemporary: temporary, itemType: type == .fileURL ? .file : .text
            )
            let id = await manager.insert(item: item, scheduleSemanticEmbedding: false)
            guard id > 0, let stored = await DeckDataStore.shared.fetchItems(ids: [id]).first else {
                throw BenchError("could not save \(text)")
            }
            return stored
        }

        let unsupported = try await save("app-only data", type: .deckUnsupported)
        let missing = try await save(URL(fileURLWithPath: root).appendingPathComponent("absent.txt").absoluteString, type: .fileURL)
        let copied = try await save("copied text")
        check(service.write([unsupported, copied, missing]), "multi-copy did not write the available content")
        check(board.string(forType: .string) == copied.searchText, "multi-copy wrote unexpected content")
        check(unsupported.timestamp == 1 && missing.timestamp == 1, "multi-copy updated omitted rows")

        let temporary = try await save("temporary")
        let permanent = try await save("permanent", temporary: false)
        let privateRow = try await save("private")
        let memory = ClipboardItem.makeFromCLI(text: "memory", tagId: -1)
        let queue = PasteQueueService.shared
        queue.stackState.setOrder(.oldestFirst)
        for (item, ephemeral) in [(temporary, false), (memory, true), (permanent, false), (privateRow, true)] {
            _ = queue.stackState.enqueue(payload: item, contentFingerprint: item.uniqueId, isEphemeral: ephemeral, now: 0)
        }
        queue.pasteAllTextItems(expectedTargetPID: ProcessInfo.processInfo.processIdentifier)
        check(queue.entries.isEmpty, "Paste All did not finish")
        check(board.string(forType: .string) == "temporary\nmemory\npermanent\nprivate", "Paste All changed the text order")
        check(board.types?.contains(service.transientPasteboardType) == true, "mixed Paste All lost its transient marker")
        check(permanent.timestamp > 1, "mixed Paste All did not update the saved row")
        check(privateRow.timestamp == 1, "mixed Paste All updated a private row")

        // Wait for the actual deletion commits, which run after the pasteboard write.
        let deadline = ContinuousClock.now + .seconds(5)
        var saved: Set<String>
        repeat {
            saved = Set(await manager.fetchAll().map(\.uniqueId))
            if !saved.contains(copied.uniqueId), !saved.contains(temporary.uniqueId) { break }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        check(!saved.contains(copied.uniqueId), "multi-copy kept a delivered temporary row")
        check(saved.contains(unsupported.uniqueId) && saved.contains(missing.uniqueId), "multi-copy deleted omitted rows")
        check(!saved.contains(temporary.uniqueId), "mixed Paste All kept a delivered temporary row")
        check(saved.contains(permanent.uniqueId) && saved.contains(privateRow.uniqueId), "mixed Paste All removed an ineligible row")
        check(!saved.contains(memory.uniqueId), "mixed Paste All stored an in-memory row")

        await CursorAssistantCheck.checkEditing(check)
        guard failures.isEmpty else { throw BenchError(failures.joined(separator: "\n")) }
    }
}
#endif
