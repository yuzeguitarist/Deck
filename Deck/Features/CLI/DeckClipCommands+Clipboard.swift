// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
@preconcurrency import SQLite

extension DeckClipCommands {
    private static let snippetLimit = 2_500
    private static let latestLimit = 12_000

    static let clipboard: [String: Command] = [
        "read": { _ in
            try await requireHistoryAccess()
            let text = await DeckDataStore.shared.fetchRecentItems(limit: 1, types: []).first?.searchText ?? ""
            return ["text": text.isEmpty ? NSNull() : text]
        },
        "clipboard.latest": { _ in
            try await requireHistoryAccess()
            guard let item = await newestItems(limit: 1).first else { return ["text": NSNull(), "item": NSNull()] }
            let fields = payload(item, textLimit: latestLimit)
            return fields.merging(["item": fields]) { first, _ in first }
        },
        "clipboard.list": list,
        "clipboard.search": search,
        "clipboard.get": get,
        "clipboard.copy": { request in
            let item = try await item(request)
            ClipboardService.shared.paste(item, asPlainText: request.flag("plain"))
            return payload(item, textLimit: snippetLimit)
        },
        "clipboard.update": update,
        "clipboard.delete": { request in
            try await requireHistoryAccess()
            let items = await DeckDataStore.shared.fetchItems(ids: try request.itemIDs("ids"))
            for item in items {
                if let id = item.id { await DeckDataStore.shared.deleteItemById(id: id) }
            }
            return ["deleted": items.compactMap(\.id)]
        },
        "clipboard.watch": watch,
        "write": write,
        "paste": paste,
        "tags.list": { _ in
            ["tags": DeckTag.assignableTags.map { ["id": $0.id, "name": $0.name, "system": $0.isSystem] }]
        },
        "transforms.list": { _ in
            ["transforms": TransformType.allCases.map { ["id": $0.stableCode, "name": NSLocalizedString($0.rawValue, comment: "Transform type display name")] }]
        },
        "transform.run": { request in
            let operation = try request.requiredString("operation")
            guard let type = TransformType.fromStableCode(operation) else {
                throw DeckClipRefusal.notFound(String(format: NSLocalizedString("找不到文本转换“%@”。", comment: "DeckClip: unknown text transform"), operation))
            }
            guard let output = TextTransformer.shared.transform(request.text("input") ?? "", type: type) else {
                throw DeckClipRefusal(code: "FAILED", message: NSLocalizedString("此转换不适用于这段文本。", comment: "DeckClip: the text does not suit the transform"))
            }
            return ["output": output]
        }
    ]

    // MARK: - Reading

    /// Newest first. With `before` the clips older than that one, so a script can page through.
    private static func list(_ request: DeckClipRequest) async throws -> [String: Any] {
        try await requireHistoryAccess()
        let limit = request.integer("limit", default: 20, in: 1...500)
        let rows = await DeckSQLManager.shared.fetchListPage(limit: limit, cursor: try await cursor(request))
        let items = await DeckSQLManager.shared.mapRowsToClipboardItems(rows, loadFullData: false)
        return ["count": items.count, "limit": limit, "items": items.map { payload($0, textLimit: snippetLimit) }]
    }

    /// Where to go on with `before`.
    private static func cursor(_ request: DeckClipRequest) async throws -> DeckSQLManager.RowCursor? {
        guard let before = request.integer("before") else { return nil }
        guard let item = await DeckDataStore.shared.fetchItems(ids: [Int64(before)]).first, let id = item.id else { throw noSuchClip }
        return DeckSQLManager.RowCursor(timestamp: item.timestamp, id: id)
    }

    /// The panel's own search: every mode and the slash rules. `before` is for rules without a keyword.
    private static func search(_ request: DeckClipRequest) async throws -> [String: Any] {
        let query = try request.requiredString("query")
        try await requireHistoryAccess()
        var parameters: [String: AIJSONValue] = ["query": .string(query)]
        let mode = request.string("mode")?.lowercased()
        // "fts" is what earlier versions called the plain text search.
        parameters["mode"] = .string(mode == nil || mode == "fts" ? "auto" : mode!)
        let limit = request.integer("limit", default: 10, in: 1...200)
        let parsed: ParsedAISearchRequest
        do {
            parsed = try AIToolService.parseSearchRequestParameters(parameters)
        } catch {
            throw DeckClipRefusal.badRequest(error.localizedDescription)
        }
        let result = await DeckDataStore.shared.searchItemsForAI(
            keyword: parsed.keyword, typeFilter: parsed.typeFilter, tagId: parsed.tagId, ruleFilters: parsed.ruleFilters,
            preferredMode: parsed.mode.searchMode, useAutoMode: parsed.mode.usesAutoFallback, limit: limit, cursor: try await cursor(request)
        )
        guard let result else {
            throw DeckClipRefusal(
                code: "FAILED", message: NSLocalizedString("无法搜索。请检查正则表达式。", comment: "AI tool search execution failed"))
        }
        return [
            "query": query, "count": result.items.count, "limit": limit, "used_mode": result.usedMode.rawValue,
            "items": result.items.map { payload($0, textLimit: snippetLimit) }
        ]
    }

    /// One clip with all of its text; an image's data and a file clip's paths when asked for.
    private static func get(_ request: DeckClipRequest) async throws -> [String: Any] {
        let item = try await item(request)
        var fields = payload(item, textLimit: .max)
        if let paths = item.filePaths, !paths.isEmpty { fields["files"] = paths }
        if request.flag("data"), item.itemType == .image, let data = item.resolvedData() {
            fields["data"] = data.base64EncodedString()
            fields["data_type"] = item.pasteboardType.rawValue
        }
        return fields
    }

    private static func watch(_ request: DeckClipRequest) async throws -> [String: Any] {
        try await requireHistoryAccess()
        let saved = NotificationCenter.default.notifications(named: .clipboardItemSaved)
        request.event("ready", [:])
        for await notification in saved {
            // The settings may have changed since, and the socket stays open for the agents of AI chats.
            guard DeckUserDefaults.cliBridgeEnabled else { throw DeckClipRefusal.turnedOff }
            // Re-validate authentication expiry on every emitted clip in Security Mode so a long-lived
            // watch cannot keep streaming protected items after lock or auth timeout (CLI-16).
            if DeckUserDefaults.securityModeEnabled, !SecurityService.shared.isRecentlyAuthenticated {
                try await requireHistoryAccess()
            }
            guard let item = notification.object as? ClipboardItem else { continue }
            request.event("clip", payload(item, textLimit: latestLimit))
        }
        return [:]
    }

    private static var noSuchClip: DeckClipRefusal {
        .notFound(NSLocalizedString("找不到此剪贴板记录。", comment: "DeckClip: no such clip"))
    }

    /// The clip a request names: by `id`, or by `index` counted from the newest, which is 1.
    private static func item(_ request: DeckClipRequest) async throws -> ClipboardItem {
        try await requireHistoryAccess()
        if let id = request.integer("id") {
            guard let item = await DeckDataStore.shared.fetchItems(ids: [Int64(id)]).first else { throw noSuchClip }
            return item
        }
        let index = request.integer("index", default: 1, in: 1...500)
        let items = await newestItems(limit: index)
        guard items.count == index, let id = items.last?.id, let item = await DeckDataStore.shared.fetchItems(ids: [id]).first else { throw noSuchClip }
        return item
    }

    private static func newestItems(limit: Int) async -> [ClipboardItem] {
        let rows = await DeckSQLManager.shared.fetchListPage(limit: limit, cursor: nil)
        return await DeckSQLManager.shared.mapRowsToClipboardItems(rows, loadFullData: false)
    }

    static func payload(_ item: ClipboardItem, textLimit: Int) -> [String: Any] {
        let text = item.searchText
        let shown = text.prefix(textLimit)
        var fields: [String: Any] = [
            "item_id": Int(item.id ?? -1),
            "unique_id": item.uniqueId,
            "type": item.itemType.rawValue,
            "text": String(shown),
            "snippet": String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(min(textLimit, snippetLimit))),
            "text_truncated": shown.endIndex < text.endIndex,
            "app_name": item.appName,
            "timestamp": Int(item.timestamp),
            "tag_id": item.tagId,
            "content_length": item.contentLength,
            "is_temporary": item.isTemporary,
            "received_from_lan": item.receivedFromLAN
        ]
        if let title = item.customTitle, !title.isEmpty { fields["custom_title"] = title }
        return fields
    }

    // MARK: - Writing

    private static func write(_ request: DeckClipRequest) async throws -> [String: Any] {
        guard let text = request.text("text"), request.string("text") != nil else {
            throw DeckClipRefusal.badRequest(NSLocalizedString("text cannot be empty", comment: "DeckClip socket bad request: text required"))
        }
        guard !ClipboardService.shared.isPaused else {
            throw DeckClipRefusal(
                code: "LOCKED",
                message: NSLocalizedString("Clipboard recording is paused", comment: "DeckClip socket error: clipboard recording paused"))
        }
        let item = ClipboardItem.makeFromCLI(text: text, tagId: tag(request) ?? -1)
        item.customTitle = ClipboardItem.normalizedCustomTitle(request.string("title"))
        if request.flag("copy") { ClipboardService.shared.paste(item, asPlainText: true) }
        guard request.flag("raw") else {
            DeckDataStore.shared.addParsedItemWithRules(item)
            return [:]
        }
        let saved = await withCheckedContinuation { continuation in
            DeckDataStore.shared.insertItem(item) { continuation.resume(returning: $0) }
        }
        return ["item_id": Int(saved.id ?? -1)]
    }

    private static func update(_ request: DeckClipRequest) async throws -> [String: Any] {
        try await requireHistoryAccess()
        let items = await DeckDataStore.shared.fetchItems(ids: try request.itemIDs("ids"))
        let tag = tag(request)
        for item in items {
            guard let id = item.id else { continue }
            if let tag { await DeckDataStore.shared.updateItemTagById(id: id, tagId: tag) }
            if request["title"] != nil { DeckDataStore.shared.updateItemCustomTitle(itemId: id, customTitle: request.string("title")) }
        }
        return ["updated": items.compactMap(\.id)]
    }

    private static func paste(_ request: DeckClipRequest) async throws -> [String: Any] {
        guard let index = request.integer("index"), (1...9).contains(index) else {
            throw DeckClipRefusal.badRequest(NSLocalizedString("index must be 1–9", comment: "DeckClip socket bad request: paste index range"))
        }
        let result = await DeckCLIBridgeActions.quickPaste(
            index: index, selectedItemId: nil, asPlainText: request.flag("plain"), pasteboardOnly: false, targetBundleId: request.string("target"))
        if case .failure(let error) = result {
            throw DeckClipRefusal(code: "PASTE_FAILED", message: error.localizedDescription)
        }
        return [:]
    }

    /// The tag a request names, made if there is none of that name, or gives the number of in `tagId`.
    /// An empty name stands for no tag; nil when the request says nothing about it.
    static func tag(_ request: DeckClipRequest) -> Int? {
        if let id = request.integer("tagId") { return id }
        guard let name = request.text("tag")?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return name.isEmpty ? -1 : SmartRuleService.shared.tag(named: name)?.id
    }
}

extension ClipboardItem {
    /// A clip of text that came from the command line.
    static func makeFromCLI(text: String, tagId: Int, appName: String = "DeckClip") -> ClipboardItem {
        ClipboardItem(
            pasteboardType: .string,
            data: Data(text.utf8),
            previewData: Data(text.prefix(250).utf8),
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "deckclip://localhost",
            appName: appName,
            searchText: text,
            contentLength: text.utf16.count,
            tagId: tagId
        )
    }
}
