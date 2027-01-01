// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import Foundation
@preconcurrency import SQLite

extension MemOptBenchmark {
    /// List rows keep only the head of long texts. Checks, on a real database, that every
    /// caller still gets the exact full text and payload, that releasing restores the
    /// head, and reports how many text bytes the list keeps resident.
    @MainActor
    static func checkDeferredSearchText(manager: DeckSQLManager) async throws {
        let boundary = String(repeating: "e\u{301}", count: ClipboardItem.listTextLength * 2)
        guard ClipboardItem.prepareDeferredText(.init(text: boundary, resolveURL: true)) == nil else {
            throw BenchError("a string at the grapheme boundary was deferred")
        }
        let url = "https://example.com/" + String(repeating: "x", count: ClipboardItem.listTextLength * 2)
        for text in [boundary + "\r\n", url] {
            guard let sample = ClipboardItem.prepareDeferredText(.init(text: text, resolveURL: true)),
                  sample.head.utf8.elementsEqual(text.prefix(ClipboardItem.listTextLength).utf8),
                  sample.tail.utf8.elementsEqual(text.suffix(ClipboardItem.listTextLength).utf8),
                  sample.url == text.asCompleteURL() else {
                throw BenchError("deferred preparation changed the exact grapheme cuts or full URL")
            }
        }

        var originals: [String: String] = [:]
        let base = Int64(Date().timeIntervalSince1970 * 1000)
        for index in 0..<40 {
            let isLarge = index % 8 == 0
            let body = String(repeating: isLarge ? "大文本内容 lorem ipsum " : "short ", count: isLarge ? 60_000 : 3)
            let text = "row \(index) " + body + (isLarge ? "\nhttps://example.com/tail-\(index) end" : "")
            let item = ClipboardItem(
                pasteboardType: .string, data: Data(text.utf8), previewData: nil,
                timestamp: base + Int64(index), appPath: "", appName: "MemOpt",
                searchText: text, contentLength: text.utf8.count
            )
            guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
                throw BenchError("insert failed at \(index)")
            }
            originals[item.uniqueId] = text
        }

        let rows = await manager.fetchListPage(limit: 50, cursor: nil)
        guard let items = await manager.preparePresentationItems(rows) else { throw BenchError("presentation was superseded") }
        guard items.count == originals.count else { throw BenchError("expected \(originals.count) rows, got \(items.count)") }

        var deferred = 0
        var residentBytes = 0
        var fullBytes = 0
        for item in items {
            guard let original = originals[item.uniqueId] else { throw BenchError("unknown row \(item.uniqueId)") }
            let isLarge = original.utf8.count > ClipboardItem.deferredSearchTextThreshold
            let head = item.listText
            residentBytes += head.utf8.count
            fullBytes += original.utf8.count
            if isLarge {
                deferred += 1
                guard head == String(original.prefix(ClipboardItem.listTextLength)) else { throw BenchError("head mismatch") }
                guard item.url == original.asCompleteURL() else { throw BenchError("url differs from full-text result") }
            } else {
                guard head == original else { throw BenchError("short text was altered") }
            }
            for length in [Const.maxSmartAnalysisLength, LaTeXPreviewRenderer.detectionSampleLimit] {
                guard item.analysisTextSource.sample(maxLength: length) == ClipboardItem.sampleText(original, maxLength: length) else {
                    throw BenchError("analysis sample (\(length)) differs from the full-text sample")
                }
            }
            let expectedLanguage = SmartTextService.shared.detectCodeLanguage(
                in: ClipboardItem.sampleText(original, maxLength: 2_048)
            )
            guard item.contextAwareCodeLanguage == expectedLanguage, item.listText == head else {
                throw BenchError("context-aware language detection changed or loaded the deferred text")
            }
            guard item.searchText == original else { throw BenchError("full text mismatch") }
            item.clearTransientVisualCaches()
            guard item.listText == (isLarge ? String(original.prefix(ClipboardItem.listTextLength)) : original) else {
                throw BenchError("release did not restore the head")
            }
            guard item.searchText == original else { throw BenchError("reload after release mismatch") }
            // Once the payload shares storage with the text, the text stays loaded.
            guard item.loadFullData() == Data(original.utf8) else { throw BenchError("payload mismatch") }
            item.clearTransientVisualCaches()
            guard item.listText == original, item.data == Data(original.utf8) else {
                throw BenchError("payload-backed text was released")
            }
        }
        guard deferred == 5 else { throw BenchError("expected 5 deferred rows, got \(deferred)") }

        // When the full text cannot be read back, the item must refuse to be written.
        guard let largeItem = items.first(where: { (originals[$0.uniqueId]?.utf8.count ?? 0) > ClipboardItem.deferredSearchTextThreshold }),
              let largeId = largeItem.id,
              let original = originals[largeItem.uniqueId] else { throw BenchError("no large row") }
        let unreadable = ClipboardItem(
            pasteboardType: .string, data: Data(), previewData: nil,
            timestamp: largeItem.timestamp, appPath: "", appName: "MemOpt",
            searchText: original, contentLength: original.utf8.count, id: largeId, uniqueId: largeItem.uniqueId, dataIsFull: false
        )
        unreadable.deferLongSearchText { nil }
        guard !unreadable.isSearchTextComplete else { throw BenchError("failed load reported as complete") }
        await manager.update(id: largeId, item: unreadable)
        guard manager.fetchSearchText(for: largeId) == original else { throw BenchError("incomplete item overwrote stored text") }

        let store = DeckDataStore.shared
        store.notePanelWillPresent()
        store.prepareInitialData()
        await store.preparedTask?.value
        guard store.preparedSnapshot != nil else { throw BenchError("panel did not prepare a deferred first page") }
        manager.reinitialize()
        store.setPanelActive(true)
        guard store.preparedSnapshot == nil, !store.preparedCommittedDuringPresentation else {
            throw BenchError("panel published a page prepared before database reopen")
        }
        await store.preparedTask?.value
        guard store.preparedCommittedDuringPresentation,
              store.items.map(\.uniqueId) == Array(items.prefix(store.initialPresentationPageSize)).map(\.uniqueId) else {
            throw BenchError("panel did not publish the same first page after database reopen")
        }
        print("MEMOPT_DEFERRED rows=\(items.count) deferred=\(deferred) resident_text_bytes=\(residentBytes) full_text_bytes=\(fullBytes)")
        try await checkHistoryUndo(manager, largeID: largeId, original: original)
    }

    /// Main-thread time spent turning the first list page into items for each panel
    /// type filter, on the database in the isolated storage.
    @MainActor
    static func measureFilterSwitch(manager: DeckSQLManager) async {
        let filters: [(name: String, types: [String]?)] = [
            ("all", nil),
            ("text", ["text", "richText", "url", "color", "code"]),
            ("image", ["image"]),
            ("file", ["file"]),
        ]
        for (name, types) in filters {
            let filter: SQLite.Expression<Bool>? = types.map { $0.contains(Col.itemType) }
            var samples: [Double] = []
            var rowCount = 0
            var longCount = 0
            for _ in 0..<5 {
                let rows = await manager.fetchListPage(filter: filter, limit: Const.pageSize, cursor: nil)
                let start = DispatchTime.now().uptimeNanoseconds
                let items = await manager.mapRowsToClipboardItems(rows, loadFullData: false)
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                rowCount = items.count
                longCount = items.filter { $0.itemType != .image && $0.listText.utf8.count < $0.contentLength / 2 }.count
            }
            samples.sort()
            print("MEMOPT_FILTER \(name) rows=\(rowCount) deferred=\(longCount) "
                + "map_ms_median=\(String(format: "%.1f", samples[2])) map_ms_max=\(String(format: "%.1f", samples[4]))")
        }
    }
}
#endif
