// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
@preconcurrency import SQLite

private enum DeckClipChatClipboardError: LocalizedError {
    case unavailable
    case imageTextUnavailable

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return NSLocalizedString("当前剪贴板没有可用于聊天的文本或图片。", comment: "DeckClip chat clipboard error: nothing usable")
        case .imageTextUnavailable:
            return NSLocalizedString("识别到了图片，但暂时无法提取其中的文字。", comment: "DeckClip chat clipboard error: OCR failed")
        }
    }
}

// MARK: - ClipboardItem convenience

extension ClipboardItem {
    /// Create a text ClipboardItem from CLI input.
    static func makeFromCLI(text: String, tagId: Int, appName: String = "DeckClip") -> ClipboardItem {
        let previewText = text.count > 250 ? String(text.prefix(250)) : text
        let previewData = previewText.data(using: .utf8)
        let data = text.data(using: .utf8) ?? Data()
        return ClipboardItem(
            pasteboardType: .string,
            data: data,
            previewData: previewData,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "deckclip://localhost",
            appName: appName,
            searchText: text,
            contentLength: text.utf16.count,
            tagId: tagId
        )
    }
}

extension DeckClipConnection {
    func authenticateClipboardHistoryAccessIfNeeded(
        id: String,
        required: Bool = DeckUserDefaults.securityModeEnabled
    ) async -> Bool {
        guard required else { return true }

        let authenticated = await SecurityService.shared.authenticate(
            reason: NSLocalizedString(
                "验证身份以允许 DeckClip 读取剪贴板历史",
                comment: "DeckClip socket authentication reason for reading clipboard history"
            )
        )
        guard authenticated else {
            sendClipboardHistoryAuthenticationRequired(id: id)
            return false
        }
        return true
    }

    nonisolated func sendClipboardHistoryAuthenticationRequired(id: String?) {
        sendError(
            id: id,
            code: "AUTHENTICATION_REQUIRED",
            message: NSLocalizedString(
                "需要验证身份后才能读取剪贴板历史",
                comment: "DeckClip socket error: clipboard history read requires authentication"
            )
        )
    }

    func handleClipboardLatest(id: String) async {
        let items = await fetchClipboardItems(limit: 1)
        guard let item = items.first else {
            sendOk(id: id, data: [
                "text": NSNull(),
                "item": NSNull()
            ])
            return
        }

        let itemPayload = clipboardItemPayload(
            item,
            textLimit: DeckClipClipboardLimits.latestTextCharacters
        )
        var data = itemPayload
        data["item"] = itemPayload as NSDictionary
        sendOk(id: id, data: data)
    }

    func handleClipboardList(id: String, limit: Int) async {
        let items = await fetchClipboardItems(limit: limit)
        sendOk(id: id, data: [
            "count": items.count,
            "limit": limit,
            "items": items.map {
                clipboardItemPayload(
                    $0,
                    textLimit: DeckClipClipboardLimits.itemSnippetCharacters
                ) as NSDictionary
            } as NSArray
        ])
    }

    nonisolated struct ClipboardSearchAuthorization: Sendable {
        let scope: UInt64?

        var isCurrent: Bool { scope == DeckSQLManager.shared.encryptedSearchScope }
    }

    func handleClipboardSearch(
        id: String,
        query: String,
        mode: String?,
        limit: Int
    ) async {
        let sqlManager = DeckSQLManager.shared
        let authorization = ClipboardSearchAuthorization(scope: sqlManager.encryptedSearchScope)
        guard await authenticateClipboardHistoryAccessIfNeeded(id: id, required: authorization.scope != nil) else { return }
        guard authorization.isCurrent else {
            sendClipboardHistoryAuthenticationRequired(id: id)
            return
        }

        let normalizedMode = mode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rows: [Row]
        let usedMode: String

        if normalizedMode == "regex" {
            rows = await sqlManager.searchWithRegex(pattern: query, limit: limit)
            usedMode = "regex"
        } else {
            rows = await sqlManager.searchWithFTS(keyword: query, limit: limit)
            usedMode = "fts"
        }

        guard authorization.isCurrent else {
            sendClipboardHistoryAuthenticationRequired(id: id)
            return
        }
        let items = await sqlManager.mapRowsToClipboardItems(rows, loadFullData: false)
        guard authorization.isCurrent else {
            sendClipboardHistoryAuthenticationRequired(id: id)
            return
        }
        sendResponse(id: id, ok: true, data: [
            "query": query,
            "count": items.count,
            "limit": limit,
            "used_mode": usedMode,
            "items": items.map {
                clipboardItemPayload(
                    $0,
                    textLimit: DeckClipClipboardLimits.itemSnippetCharacters
                ) as NSDictionary
            } as NSArray
        ], error: nil, clipboardSearch: authorization)
    }

    private func fetchClipboardItems(limit: Int) async -> [ClipboardItem] {
        let safeLimit = max(1, min(limit, DeckClipClipboardLimits.maxItemsLimit))
        let rows = await DeckSQLManager.shared.fetchListPage(limit: safeLimit, cursor: nil)
        return await DeckSQLManager.shared.mapRowsToClipboardItems(rows, loadFullData: false)
    }

    private func clipboardItemPayload(_ item: ClipboardItem, textLimit: Int) -> [String: Any] {
        let limitedText = limitText(item.searchText, maxCharacters: textLimit)
        let snippetText = limitText(
            item.searchText.trimmingCharacters(in: .whitespacesAndNewlines),
            maxCharacters: DeckClipClipboardLimits.itemSnippetCharacters
        )

        var payload: [String: Any] = [
            "item_id": Int(item.id ?? -1),
            "unique_id": item.uniqueId,
            "type": item.itemType.rawValue,
            "text": limitedText.text,
            "snippet": snippetText.text,
            "text_truncated": limitedText.truncated,
            "app_name": item.appName,
            "timestamp": Int(item.timestamp),
            "tag_id": item.tagId,
            "content_length": item.contentLength,
            "is_temporary": item.isTemporary,
            "received_from_lan": item.receivedFromLAN
        ]

        if let title = item.customTitle, !title.isEmpty {
            payload["custom_title"] = title
        }

        return payload
    }

    private func limitText(_ text: String, maxCharacters: Int) -> (text: String, truncated: Bool) {
        guard maxCharacters > 0 else { return ("", !text.isEmpty) }
        guard text.count > maxCharacters else { return (text, false) }
        return (String(text.prefix(maxCharacters)), true)
    }

    @MainActor
    func handleAIChatClipboardRead(id: String) async {
        do {
            let payload = try await currentChatClipboardPayload()
            sendOk(id: id, data: payload)
        } catch {
            sendError(id: id, code: "CHAT_CLIPBOARD_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    private func currentChatClipboardPayload() async throws -> [String: Any] {
        guard let item = ClipboardItem(with: NSPasteboard.general) else {
            throw DeckClipChatClipboardError.unavailable
        }

        if item.itemType == .image || item.isFileURLImage {
            let attachment = try await imageAttachmentForChat(from: item)
            let payload = DeckClipChatAttachmentPayload(attachment).dictionary
            return [
                "attachment": payload,
                "attachments": [payload]
            ]
        }

        let text = item.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw DeckClipChatClipboardError.unavailable
        }
        return ["text": text]
    }

    @MainActor
    private func imageAttachmentForChat(from item: ClipboardItem) async throws -> AIMessageAttachment {
        if let attachment = AIMessageAttachment.fromClipboardItem(item) {
            return attachment
        }

        let ocrText: String?
        if item.isFileURLImage,
           let path = item.filePaths?.first {
            ocrText = await withCheckedContinuation { continuation in
                OCRService.shared.recognizeText(from: URL(fileURLWithPath: path)) { result in
                    continuation.resume(returning: result)
                }
            }
        } else if let imageData = item.resolvedData() {
            ocrText = await withCheckedContinuation { continuation in
                OCRService.shared.recognizeText(from: imageData) { result in
                    continuation.resume(returning: result)
                }
            }
        } else {
            ocrText = nil
        }

        let trimmed = ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            throw DeckClipChatClipboardError.imageTextUnavailable
        }

        return AIMessageAttachment(
            type: .imageOCR,
            displayText: chatAttachmentPreviewText(trimmed),
            fullContent: trimmed,
            ocrText: trimmed,
            sourceItemId: item.id.map(String.init) ?? item.uniqueId
        )
    }

    private func chatAttachmentPreviewText(_ text: String, maxCharacters: Int = 9) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let short = String(trimmed.prefix(maxCharacters))
        return trimmed.count > maxCharacters ? short + "..." : short
    }

    // MARK: - Helpers

    func resolveTagId(from args: [String: Any]) -> Int {
        if let tagId = args["tagId"] as? Int { return tagId }
        if let tagIdStr = args["tagId"] as? String, let tid = Int(tagIdStr) { return tid }

        if let tagName = args["tag"] as? String {
            let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
            if let tid = Int(trimmed) { return tid }
            let allTags = DeckTag.systemTags + DeckUserDefaults.userTags
            if let tag = allTags.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return tag.id
            }
        }
        return -1
    }
}
