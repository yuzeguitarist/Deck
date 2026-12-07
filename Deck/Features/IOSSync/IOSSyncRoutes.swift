// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

nonisolated func iosSyncShortcutUserMessage(for errorCode: String) -> String {
    switch errorCode {
    case "invalid_pairing":
        return NSLocalizedString(
            "配对码无效。请在快捷指令中输入与 Mac 端 Deck 设置一致的配对码。",
            comment: "iOS sync shortcut error invalid_pairing"
        )
    case "paused":
        return NSLocalizedString(
            "Mac 端剪贴板监听已暂停，请先在 Deck 中恢复后再试。",
            comment: "iOS sync shortcut error paused"
        )
    case "empty":
        return NSLocalizedString(
            "没有可上传的文本（剪贴板为空或只有非文本内容）。",
            comment: "iOS sync shortcut error empty"
        )
    case "download_token_invalid":
        return NSLocalizedString(
            "下载令牌无效或已过期，请重新在 Mac 端拉取。",
            comment: "iOS sync shortcut error download_token_invalid"
        )
    case "payload_too_large":
        return NSLocalizedString(
            "单个文件过大，超过 iOS 同步当前限制。",
            comment: "iOS sync shortcut error payload_too_large"
        )
    default:
        return NSLocalizedString(
            "同步失败，请检查网络与 Mac 端 iOS 同步开关。",
            comment: "iOS sync shortcut error generic"
        )
    }
}

fileprivate func iosSyncParsePairingCode(from request: IOSSyncRequest) -> String? {
    if let json = try? JSONDecoder().decode(IOSSyncPairingBody.self, from: request.body),
       let code = json.pairingCode?.trimmingCharacters(in: .whitespacesAndNewlines),
       !code.isEmpty {
        return code
    }
    let ct = request.headers["content-type"]?.lowercased() ?? ""
    if ct.contains("application/x-www-form-urlencoded"),
       let s = String(data: request.body, encoding: .utf8) {
        let parts = s.split(separator: "&")
        for part in parts {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2, kv[0] == "pairingCode" {
                return kv[1].removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }
    return nil
}

fileprivate func iosSyncAuthenticate(_ request: IOSSyncRequest) -> Bool {
    guard let code = iosSyncParsePairingCode(from: request) else { return false }
    return IOSSyncPairingStore.verify(code)
}

/// When `Accept` contains both `text/plain` and `application/json`, the JSON envelope wins (matches current Shortcuts).
fileprivate func iosSyncHttpPrefersPlainText(_ request: IOSSyncRequest) -> Bool {
    let accept = request.headers["accept"]?.lowercased() ?? ""
    return accept.contains("text/plain") && !accept.contains("application/json")
}

fileprivate func iosSyncMakeTextItem(text: String) -> ClipboardItem {
    let previewText = text.count > 250 ? String(text.prefix(250)) : text
    let previewData = previewText.data(using: .utf8)
    let contentLength = text.utf16.count
    let data = text.data(using: .utf8) ?? Data()
    return ClipboardItem(
        pasteboardType: .string,
        data: data,
        previewData: previewData,
        timestamp: Int64(Date().timeIntervalSince1970),
        appPath: "ios-sync://iphone",
        appName: NSLocalizedString("iOS 同步", comment: "App name for iOS sync clipboard item"),
        searchText: text,
        contentLength: contentLength,
        tagId: -1
    )
}

fileprivate func iosSyncExtractPushText(from request: IOSSyncRequest) -> String? {
    if let j = try? JSONDecoder().decode(IOSSyncPushJSONBody.self, from: request.body),
       let t = j.text {
        return t
    }
    let ct = request.headers["content-type"]?.lowercased() ?? ""
    if ct.contains("application/x-www-form-urlencoded"),
       let s = String(data: request.body, encoding: .utf8) {
        let parts = s.split(separator: "&")
        for part in parts {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2, kv[0] == "text" {
                return kv[1].removingPercentEncoding
            }
        }
    }
    return nil
}

fileprivate func iosSyncHandlePairVerify(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    guard iosSyncAuthenticate(request) else {
        return .okJSON(IOSSyncPushJSONResponse(ok: false, itemId: nil, error: "invalid_pairing"))
    }
    return .okJSON(IOSSyncPushJSONResponse(ok: true, itemId: nil, error: nil))
}

fileprivate func iosSyncHandlePullPlainText(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    guard iosSyncAuthenticate(request) else {
        return .unauthorizedPlain("invalid_pairing")
    }
    let item = await DeckDataStore.fetchLatestIOSSyncPullableItemFromSQL()
    guard let item else {
        return .noContent()
    }
    let text = item.searchText
    return text.isEmpty ? .noContent() : .okPlainText(text)
}

fileprivate func iosSyncHandlePullJSONEnvelope(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    guard iosSyncAuthenticate(request) else {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: false,
            empty: true,
            text: nil,
            error: "invalid_pairing",
            message: iosSyncShortcutUserMessage(for: "invalid_pairing"),
            itemId: nil
        ))
    }

    let item = await DeckDataStore.fetchLatestIOSSyncPullableItemFromSQL()
    guard let item else {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: true,
            empty: true,
            text: nil,
            error: nil,
            message: nil,
            itemId: nil
        ))
    }

    let text = item.searchText
    if text.isEmpty {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: true,
            empty: true,
            text: nil,
            error: nil,
            message: nil,
            itemId: nil
        ))
    }
    return .okJSON(IOSSyncShortcutJSONEnvelope(
        ok: true,
        empty: false,
        text: text,
        error: nil,
        message: nil,
        itemId: nil
    ))
}

fileprivate func iosSyncFinalizePush(saved: ClipboardItem) {
    Task { @MainActor in
        await DeckDataStore.shared.applyIOSSyncInsertAfterSave(savedItem: saved, shouldSyncToCloud: true)
        DeckUserDefaults.iosSyncLastSyncAt = Date()
        // `paste` must still run on the main thread (NSPasteboard). Deferred to the next runloop turn so it does not pile onto the same synchronous main-thread work as finishing the HTTP response.
        let item = saved
        DispatchQueue.main.async {
            ClipboardService.shared.paste(item, asPlainText: true)
        }
    }
}

fileprivate func iosSyncFinalizeBinaryPush(saved: ClipboardItem) {
    Task { @MainActor in
        await DeckDataStore.shared.applyIOSSyncInsertAfterSave(savedItem: saved, shouldSyncToCloud: true)
        DeckUserDefaults.iosSyncLastSyncAt = Date()
        let item = saved
        DispatchQueue.main.async {
            ClipboardService.shared.paste(item, asPlainText: false)
        }
    }
}

fileprivate func iosSyncHandlePushPlainText(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    if ClipboardService.shared.isPaused {
        return .lockedPlain("paused")
    }
    guard iosSyncAuthenticate(request) else {
        return .unauthorizedPlain("invalid_pairing")
    }
    guard let text = iosSyncExtractPushText(from: request),
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return .badRequestPlain("empty")
    }
    let item = iosSyncMakeTextItem(text: text)
    let itemId = await DeckSQLManager.shared.insert(item: item)
    let saved = item
    saved.id = itemId
    iosSyncFinalizePush(saved: saved)
    return .okPlainText("OK")
}

fileprivate func iosSyncHandlePushJSONEnvelope(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    if ClipboardService.shared.isPaused {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: false,
            empty: false,
            text: nil,
            error: "paused",
            message: iosSyncShortcutUserMessage(for: "paused"),
            itemId: nil
        ))
    }
    guard iosSyncAuthenticate(request) else {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: false,
            empty: false,
            text: nil,
            error: "invalid_pairing",
            message: iosSyncShortcutUserMessage(for: "invalid_pairing"),
            itemId: nil
        ))
    }
    guard let text = iosSyncExtractPushText(from: request),
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: false,
            empty: false,
            text: nil,
            error: "empty",
            message: iosSyncShortcutUserMessage(for: "empty"),
            itemId: nil
        ))
    }
    let item = iosSyncMakeTextItem(text: text)
    let itemId = await DeckSQLManager.shared.insert(item: item)
    let saved = item
    saved.id = itemId
    iosSyncFinalizePush(saved: saved)
    return .okJSON(IOSSyncShortcutJSONEnvelope(
        ok: true,
        empty: false,
        text: nil,
        error: nil,
        message: nil,
        itemId: itemId
    ))
}

private struct IOSSyncItemPullBinaryMeta: Sendable {
    let fileName: String
    let mime: String
}

fileprivate func iosSyncItemPullBinaryMeta(item: ClipboardItem) -> IOSSyncItemPullBinaryMeta? {
    if item.pasteboardType == .fileURL {
        let paths = item.normalizedFilePaths
        guard paths.count == 1 else { return nil }
        let path = paths[0]
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let name = (path as NSString).lastPathComponent
        let safe = LANFileArchiver.safeFileName(name, defaultName: "attachment.bin")
        let mime = iosSyncMimeTypeForDownload(fileName: safe, item: item)
        return IOSSyncItemPullBinaryMeta(fileName: safe, mime: mime)
    }
    if item.itemType == .image {
        return IOSSyncItemPullBinaryMeta(fileName: "image.png", mime: "image/png")
    }
    return nil
}

fileprivate func iosSyncHandleItemPull(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    guard iosSyncAuthenticate(request) else {
        return .okJSON(IOSSyncItemPullJSONResponse(
            ok: false,
            empty: true,
            itemKind: nil,
            text: nil,
            fileName: nil,
            mimeType: nil,
            downloadToken: nil,
            error: "invalid_pairing",
            message: iosSyncShortcutUserMessage(for: "invalid_pairing")
        ))
    }

    let emptyOk = IOSSyncItemPullJSONResponse(
        ok: true,
        empty: true,
        itemKind: nil,
        text: nil,
        fileName: nil,
        mimeType: nil,
        downloadToken: nil,
        error: nil,
        message: nil
    )

    guard let item = await DeckDataStore.fetchLatestIOSSyncUnifiedPullableItemFromSQL() else {
        return .okJSON(emptyOk)
    }

    switch item.itemType {
    case .text, .code, .url, .color, .richText:
        let text = item.searchText
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .okJSON(emptyOk)
        }
        return .okJSON(IOSSyncItemPullJSONResponse(
            ok: true,
            empty: false,
            itemKind: "text",
            text: text,
            fileName: nil,
            mimeType: nil,
            downloadToken: nil,
            error: nil,
            message: nil
        ))
    case .image, .file:
        guard let id = item.id, id > 0, let meta = iosSyncItemPullBinaryMeta(item: item) else {
            return .okJSON(emptyOk)
        }
        let token = IOSSyncItemDownloadTokenStore.shared.mintToken(itemId: id)
        let kind = item.itemType == .image ? "image" : "file"
        return .okJSON(IOSSyncItemPullJSONResponse(
            ok: true,
            empty: false,
            itemKind: kind,
            text: nil,
            fileName: meta.fileName,
            mimeType: meta.mime,
            downloadToken: token,
            error: nil,
            message: nil
        ))
    }
}

fileprivate func iosSyncHandleItemDownload(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    let prefix = "/ios-sync/v1/item/download/"
    guard request.path.hasPrefix(prefix) else { return .notFound() }
    let rest = String(request.path.dropFirst(prefix.count))
    let token = rest.split(separator: "/").first.map(String.init) ?? rest
    guard let itemId = IOSSyncItemDownloadTokenStore.shared.consumeToken(token),
          let row = await DeckSQLManager.shared.fetch(id: itemId),
          let item = DeckSQLManager.shared.rowToClipboardItem(row, loadFullData: true),
          let payload = iosSyncExportPayloadForDownload(item: item) else {
        return .gonePlain(iosSyncShortcutUserMessage(for: "download_token_invalid"))
    }
    let disp = iosSyncRFC5987DispositionFileName(payload.fileName)
    return .okBinary(data: payload.data, contentType: payload.mime, contentDisposition: disp)
}

fileprivate func iosSyncHandleBinaryPush(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    if ClipboardService.shared.isPaused {
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: false,
            empty: false,
            error: "paused",
            message: iosSyncShortcutUserMessage(for: "paused"),
            itemId: nil,
            itemType: nil,
            fileName: nil
        ))
    }
    guard iosSyncAuthenticateHeaders(request.headers) else {
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: false,
            empty: false,
            error: "invalid_pairing",
            message: iosSyncShortcutUserMessage(for: "invalid_pairing"),
            itemId: nil,
            itemType: nil,
            fileName: nil
        ))
    }
    guard let srcURL = request.bodyFileURL else {
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: false,
            empty: false,
            error: "empty",
            message: NSLocalizedString("未收到文件内容。", comment: "iOS sync binary push empty body"),
            itemId: nil,
            itemType: nil,
            fileName: nil
        ))
    }
    var didMoveUploadSource = false
    defer {
        if !didMoveUploadSource, FileManager.default.fileExists(atPath: srcURL.path) {
            try? FileManager.default.removeItem(at: srcURL)
        }
    }

    let contentType = request.headers["content-type"]
    let rawKind = request.headers[IOSSyncBinaryHTTPHeaders.itemKind]
    let headerName = request.headers[IOSSyncBinaryHTTPHeaders.filename]

    guard let uploadBytes = try? Data(contentsOf: srcURL, options: [.mappedIfSafe]), !uploadBytes.isEmpty else {
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: false,
            empty: false,
            error: "empty",
            message: NSLocalizedString("未收到文件内容。", comment: "iOS sync binary push empty body"),
            itemId: nil,
            itemType: nil,
            fileName: nil
        ))
    }

    let lowerContentType = contentType?.lowercased() ?? ""
    let baseContentType = lowerContentType
        .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
        .first
        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    let isMultipartUpload = baseContentType == "multipart/form-data"
        && iosSyncMultipartBoundary(fromLowercasedContentType: lowerContentType) != nil
    let normalized = iosSyncNormalizeBinaryPushUpload(contentType: contentType, headerFileName: headerName, data: uploadBytes)
    await log.debug("IOSSync binary/push Content-Type=\(contentType ?? "") rawBytes=\(uploadBytes.count) normalizedBytes=\(normalized.payload.count) mime=\(normalized.mimeForHeuristic)")

    /// A clipboard coerced to a "file" is usually `text/plain` / `application/octet-stream` / multipart; saving it as a file would show a meaningless .txt item in Deck, so treat it as a plain-text item like text/push instead.
    if let text = iosSyncBinaryPushPromotedPlainText(normalized: normalized, itemKindHeader: rawKind),
       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        let item = iosSyncMakeTextItem(text: text)
        let itemId = await DeckSQLManager.shared.insert(item: item)
        let saved = item
        saved.id = itemId
        iosSyncFinalizePush(saved: saved)
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: true,
            empty: false,
            error: nil,
            message: nil,
            itemId: itemId,
            itemType: "text",
            fileName: nil
        ))
    }

    let effectiveHeaderName = normalized.filenameForExtensionGuard ?? headerName
    let defaultName = iosSyncDefaultFileName(contentType: normalized.mimeForHeuristic, declaredKind: rawKind)
    let safeOriginal = iosSyncSanitizedOriginalFileName(headerName: effectiveHeaderName)
    let ext = (safeOriginal as NSString).pathExtension.lowercased()
    let finalBaseName: String = (!ext.isEmpty && ext != "bin") ? safeOriginal : LANFileArchiver.safeFileName(defaultName, defaultName: defaultName)

    let storage = DeckSQLManager.shared.getStorageDirectory()
    let root = URL(fileURLWithPath: storage, isDirectory: true)
        .appendingPathComponent("LANReceived", isDirectory: true)
        .appendingPathComponent("IOSSync", isDirectory: true)
    let unique = "\(LANFileArchiver.safeTransferComponent(UUID().uuidString))-\(Int(Date().timeIntervalSince1970 * 1000))"
    let dir = root.appendingPathComponent(unique, isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let destName = LANFileArchiver.safeFileName(finalBaseName, defaultName: defaultName)
        let dest = dir.appendingPathComponent(destName)
        if !isMultipartUpload, normalized.payload.count == uploadBytes.count {
            try FileManager.default.moveItem(at: srcURL, to: dest)
            didMoveUploadSource = true
        } else {
            try normalized.payload.write(to: dest, options: .atomic)
        }

        guard let item = iosSyncMakeFileURLClipboardItem(fileURL: dest) else {
            return .okJSON(IOSSyncBinaryPushJSONResponse(
                ok: false,
                empty: false,
                error: "save_failed",
                message: NSLocalizedString("无法生成剪贴板条目。", comment: "iOS sync binary push item failed"),
                itemId: nil,
                itemType: nil,
                fileName: nil
            ))
        }
        let itemId = await DeckSQLManager.shared.insert(item: item)
        let saved = item
        saved.id = itemId
        let responseType = saved.itemType == .image ? "image" : "file"
        let outName = (dest.path as NSString).lastPathComponent
        iosSyncFinalizeBinaryPush(saved: saved)
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: true,
            empty: false,
            error: nil,
            message: nil,
            itemId: itemId,
            itemType: responseType,
            fileName: outName
        ))
    } catch {
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: false,
            empty: false,
            error: "save_failed",
            message: error.localizedDescription,
            itemId: nil,
            itemType: nil,
            fileName: nil
        ))
    }
}

func iosSyncDispatchHTTPRequest(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    let method = request.method.uppercased()
    let path = request.path

    if method == "GET", path == "/ios-sync/v1/health" {
        return .okPlainText("ok")
    }

    if method == "GET", path.hasPrefix("/ios-sync/v1/shortcut/") {
        let rest = String(path.dropFirst("/ios-sync/v1/shortcut/".count))
        let token = rest.split(separator: "/").first.map(String.init) ?? rest
        guard iosSyncShortcutDownloadTokenBox.isValid(token) else {
            return .notFound()
        }
        let (host, ports) = await MainActor.run {
            let svc = IOSSyncService.shared
            let h = svc.primaryHostIPv4 ?? LANNetwork.anyPrivateIPv4Address()
            let p = svc.activePorts.isEmpty ? IOSSyncHTTPConfig.candidatePorts.map(Int.init) : svc.activePorts
            return (h, p)
        }
        guard let host else {
            return .badRequestPlain("no_lan_ip")
        }
        let workflowName = NSLocalizedString("Deck iOS 同步", comment: "iOS Sync shortcut title")
        do {
            let (data, warn) = try await IOSSyncShortcutSigningWorker.shared.buildAndSign(
                host: host,
                ports: ports,
                workflowName: workflowName
            )
            await MainActor.run {
                IOSSyncService.shared.applyShortcutSigningWarningForDownload(warn)
            }
            return .shortcutDownload(data)
        } catch {
            return .badRequestPlain("shortcut_build_failed")
        }
    }

    if method == "GET", path.hasPrefix("/ios-sync/v1/item/download/") {
        return await iosSyncHandleItemDownload(request)
    }

    if method != "POST" {
        return .methodNotAllowed()
    }

    switch path {
    case "/ios-sync/v1/text/pull":
        if iosSyncHttpPrefersPlainText(request) {
            return await iosSyncHandlePullPlainText(request)
        }
        return await iosSyncHandlePullJSONEnvelope(request)
    case "/ios-sync/v1/text/push":
        if iosSyncHttpPrefersPlainText(request) {
            return await iosSyncHandlePushPlainText(request)
        }
        return await iosSyncHandlePushJSONEnvelope(request)
    case "/ios-sync/v1/item/pull":
        return await iosSyncHandleItemPull(request)
    case "/ios-sync/v1/binary/push":
        return await iosSyncHandleBinaryPush(request)
    case "/ios-sync/v1/pair/verify":
        return await iosSyncHandlePairVerify(request)
    default:
        return .notFound()
    }
}
