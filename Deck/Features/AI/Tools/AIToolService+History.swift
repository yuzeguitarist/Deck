// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Tools for working with clips once they are found: reading, sorting, copying and queueing them.

import Foundation

extension AIToolService {
    /// What one call returns at most. More would push out the rest of the chat.
    private static let readingLimit = 60_000

    func executeRead(_ call: AIToolCall) async -> AIToolExecutionResult {
        let items = await items(in: call)
        guard !items.isEmpty else { return failed(call, "There is no item with this item_id. Search for it first.") }
        let share = isInScript ? .max : max(2_000, Self.readingLimit / items.count)
        let rows = items.prefix(isInScript ? 1_000 : 20).map { item -> AIJSONValue in
            let text = item.searchText
            let start = max(0, call.parameters["offset"]?.intValue ?? 0)
            let shown = text.dropFirst(start).prefix(share)
            var row = description(of: item)
            row["text"] = .string(String(shown))
            if start + shown.count < text.count {
                row["next_offset"] = .number(Double(start + shown.count))
                row["length"] = .number(Double(text.count))
            }
            if let paths = item.filePaths, !paths.isEmpty { row["files"] = .array(paths.map { .string($0) }) }
            return .object(row)
        }
        return succeeded(call, ["items": .array(rows)])
    }

    /// What identifies a clip to a model.
    func description(of item: ClipboardItem) -> [String: AIJSONValue] {
        var row: [String: AIJSONValue] = [
            "item_id": .number(Double(item.id ?? -1)),
            "type": .string(item.itemType.rawValue),
            "app": .string(item.appName),
            "time": .string(Self.time.string(from: Date(timeIntervalSince1970: TimeInterval(item.timestamp))))
        ]
        if let title = item.customTitle, !title.isEmpty { row["title"] = .string(title) }
        if let tag = DeckTag.assignableTags.first(where: { $0.id == item.tagId }) { row["tag"] = .string(tag.name) }
        return row
    }

    /// The call with what its clips say: the person sees what it is about, not just numbers.
    func naming(_ items: [ClipboardItem], in call: AIToolCall) -> AIToolCall {
        var call = call
        call.parameters["item_texts"] = .array(items.map { item in
            let text = item.customTitle ?? item.searchText
            return .string(String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(items.count == 1 ? 1_200 : 160)))
        })
        return call
    }

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    // MARK: - Sorting

    func executeListTags(_ call: AIToolCall) async -> AIToolExecutionResult {
        succeeded(call, ["tags": .array(DeckTag.assignableTags.map { .string($0.name) })])
    }

    func executeUpdate(_ call: AIToolCall) async -> AIToolExecutionResult {
        let items = await items(in: call)
        guard !items.isEmpty else { return failed(call, "There is no item with this item_id. Search for it first.") }
        let (title, tagName) = (call.parameters["title"]?.stringValue, call.parameters["tag"]?.stringValue?.trimmingCharacters(in: .whitespaces))
        guard title != nil || tagName != nil else { return failed(call, "Give a tag or a title.") }
        let call = naming(items, in: call)
        guard await mayRun(call, risk: .changes) else { return denied(call) }
        // An empty name takes the tag off.
        let tag = tagName.flatMap { $0.isEmpty ? -1 : smartRuleService.tag(named: $0)?.id }
        for id in items.compactMap(\.id) {
            if let tag { await DeckDataStore.shared.updateItemTagById(id: id, tagId: tag) }
            if let title { DeckDataStore.shared.updateItemCustomTitle(itemId: id, customTitle: title) }
        }
        return succeeded(call, ["updated": .number(Double(items.count))])
    }

    // MARK: - Using

    func executeCopy(_ call: AIToolCall) async -> AIToolExecutionResult {
        let isPlain = call.parameters["plain"] == .bool(true)
        var call = call
        let item: ClipboardItem
        if let text = call.parameters["text"]?.stringValue, !text.isEmpty {
            item = ClipboardItem.makeFromAI(text: text)
        } else if let found = await items(in: call).first {
            item = found
            call = naming([found], in: call)
        } else {
            return failed(call, "Give a text, or the item_id of a clip.")
        }
        guard await mayRun(call, risk: .changes) else { return denied(call) }
        ClipboardService.shared.paste(item, asPlainText: isPlain)
        return succeeded(call)
    }

    func executeQueue(_ call: AIToolCall) async -> AIToolExecutionResult {
        let texts = call.parameters["texts"].map(Self.parseStringArray) ?? []
        let items = texts.isEmpty ? await items(in: call) : texts.map { ClipboardItem.makeFromAI(text: $0) }
        guard !items.isEmpty else { return failed(call, "Give item_ids of clips that exist, or texts.") }
        let call = naming(items, in: call)
        guard await mayRun(call, risk: .changes) else { return denied(call) }
        let queue = PasteQueueService.shared
        if !queue.isQueueMode { queue.toggleQueueMode() }

        let existingUniqueIDs = Set(queue.entries.map(\.payload.uniqueId))
        var seenNewUniqueIDs: Set<String> = []
        var alreadyInQueueBefore = 0
        var uniqueNewItems: [ClipboardItem] = []
        var duplicateNewItems: [ClipboardItem] = []
        uniqueNewItems.reserveCapacity(items.count)
        for item in items {
            if existingUniqueIDs.contains(item.uniqueId) {
                alreadyInQueueBefore += 1
            } else if seenNewUniqueIDs.insert(item.uniqueId).inserted {
                uniqueNewItems.append(item)
            } else {
                duplicateNewItems.append(item)
            }
        }

        let remainingCapacity = max(0, PasteStackState<ClipboardItem>.defaultCapacity - queue.entries.count)
        let admittedNew = Array(uniqueNewItems.prefix(remainingCapacity))
        var rejectedUniqueIDs = Set(uniqueNewItems.dropFirst(admittedNew.count).map(\.uniqueId))
        // Preserve requested paste order for the admitted subset when prepending into a Newest First stack.
        let orderedToInsert = queue.order == .newestFirst ? Array(admittedNew.reversed()) : admittedNew

        var insertedCount = 0
        var admittedUniqueIDs: Set<String> = []
        var alreadyPresentCount = alreadyInQueueBefore
        for item in orderedToInsert {
            switch queue.addToQueueWithOutcome(item) {
            case .inserted:
                insertedCount += 1
                admittedUniqueIDs.insert(item.uniqueId)
            case .alreadyPresent:
                alreadyPresentCount += 1
                admittedUniqueIDs.insert(item.uniqueId)
            case .full:
                rejectedUniqueIDs.insert(item.uniqueId)
            }
        }
        // Only count in-request duplicates as already queued when that item actually entered the queue.
        for duplicate in duplicateNewItems where admittedUniqueIDs.contains(duplicate.uniqueId) {
            alreadyPresentCount += 1
        }
        let rejectedCount = rejectedUniqueIDs.count

        if insertedCount == 0 && rejectedCount > 0 {
            return failed(call, "The paste queue is full (maximum \(PasteStackState<ClipboardItem>.defaultCapacity) items).")
        }
        var payload: [String: AIJSONValue] = [
            "queued": .number(Double(insertedCount)),
            "note": .string(
                insertedCount > 0
                    ? "The person pastes them one after another with the queue's shortcut."
                    : "The requested clips are already in the paste queue."
            )
        ]
        if alreadyPresentCount > 0 {
            payload["already_queued"] = .number(Double(alreadyPresentCount))
        }
        if rejectedCount > 0 {
            payload["skipped_capacity"] = .number(Double(rejectedCount))
        }
        return succeeded(call, payload)
    }

    func executeStatistics(_ call: AIToolCall) async -> AIToolExecutionResult {
        let days = min(max(call.parameters["days"]?.intValue ?? 30, 1), 3_650)
        let since = Int64(Date().timeIntervalSince1970) - Int64(days) * 86_400
        let statistics = await DeckSQLManager.shared.statistics(since: since)
        func counts(_ rows: [DeckSQLManager.Statistics.Count]) -> AIJSONValue {
            .array(rows.map { .object(["name": .string($0.name), "count": .number(Double($0.count))]) })
        }
        return succeeded(call, [
            "days": .number(Double(days)), "items": .number(Double(statistics.total)), "items_ever": .number(Double(await DeckSQLManager.shared.count())),
            "by_type": counts(statistics.types), "by_app": counts(statistics.apps)
        ])
    }

    // MARK: - Texts

    func executeTransform(_ call: AIToolCall) async -> AIToolExecutionResult {
        guard let operation = text("operation", in: call), let type = TransformType.fromStableCode(operation) else {
            return failed(call, "operation must be one of: " + TransformType.allCases.map(\.stableCode).joined(separator: ", "))
        }
        guard let input = await subject(of: call) else { return failed(call, "Give a text, or the item_id of a clip.") }
        guard let output = TextTransformer.shared.transform(input, type: type) else { return failed(call, "This text cannot be converted that way.") }
        return succeeded(call, ["output": .string(isInScript ? output : String(output.prefix(Self.readingLimit)))])
    }

    func executeListTemplates(_ call: AIToolCall) async -> AIToolExecutionResult {
        let words = (text("query", in: call) ?? "").lowercased().split(separator: " ")
        let service = TemplateLibraryService.shared
        let libraries = service.libraries.map { library -> AIJSONValue in
            let templates = service.getItems(for: library).map(\.searchText).filter { text in words.allSatisfy { text.lowercased().contains($0) } }
            return .object(["library": .string(library.name), "templates": .array(templates.prefix(50).map { .string(String($0.prefix(400))) })])
        }
        return succeeded(call, ["libraries": .array(libraries)])
    }

    func executeSaveTemplate(_ call: AIToolCall) async -> AIToolExecutionResult {
        guard let text = await subject(of: call) else { return failed(call, "Give a text, or the item_id of a clip.") }
        var asked = call
        if self.text("text", in: call) == nil {
            asked.parameters["item_texts"] = .array([.string(String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1_200)))])
        }
        guard await mayRun(asked, risk: .changes) else { return denied(call) }
        guard !DeckSQLManager.shared.encryptionMigrationInProgress else {
            return failed(call, "Security Mode encryption migration is in progress; please try again shortly.")
        }
        let service = TemplateLibraryService.shared
        let name = self.text("library", in: call)
        let library = name.map { service.getLibrary(byName: $0) ?? service.createLibrary(name: $0) } ?? service.libraries.first
            ?? service.createLibrary(name: NSLocalizedString("模版", comment: "AI tool: name of the template library that is created when there is none"))
        guard service.addTextItem(text, to: library) else {
            return failed(call, "Template could not be saved right now; please try again.")
        }
        return succeeded(call, ["library": .string(library.name)])
    }
}

extension ClipboardItem {
    /// A clip of text the AI wrote.
    static func makeFromAI(text: String) -> ClipboardItem {
        ClipboardItem(
            pasteboardType: .string, data: Data(text.utf8), previewData: nil, timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "", appName: "Deck AI", searchText: text, contentLength: text.utf16.count)
    }
}
