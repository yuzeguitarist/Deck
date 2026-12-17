// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Run the real request handler without starting Deck or opening a socket.
@main
private struct MutationTests {
    static func main() async {
        let store = DeckDataStore.shared
        let clipboard = ClipboardService.shared
        let success = #"{"success":true}"#
        let failure = #"{"success":false}"#
        var errors: [String] = []

        func check(_ path: String, _ body: String, _ status: Int, _ json: String? = nil,
                   method: String = "POST", expired: Bool = false) async {
            let request = OrbitCLIBridgeRequest(method: method, path: path, query: [:], headers: [:], body: Data(body.utf8))
            let lifetime = OrbitRequestLifetime(acceptedAt: .now)
            store.request = lifetime
            if expired { lifetime.close() }
            let response = await withCheckedContinuation { continuation in
                OrbitCLIBridgeService.handleRequest(request, lifetime: lifetime) { continuation.resume(returning: $0) }
            }
            if response.statusCode != status {
                errors.append("\(path) \(body) returned \(response.statusCode), expected \(status)")
            }
            if path == "/orbit/recent", response.headers["Orbit-Bridge-Version"] != "2" {
                errors.append("\(path) did not advertise bridge version 2")
            }
            if let json, response.body != Data(json.utf8) || response.headers["Content-Type"] != "application/json; charset=utf-8" {
                errors.append("\(path) \(body) did not return \(json) as JSON")
            }
        }

        await check("/orbit/recent", "", 200, "[]", method: "GET")
        await check("/orbit/copy", #"{"uniqueId":" ok "}"#, 200, #"{"success":true,"changeCount":42}"#)
        await check("/orbit/copy", #"{"uniqueId":"failed"}"#, 500, failure)
        await check("/orbit/copy", #"{"uniqueId":"missingRevision"}"#, 500, failure)
        await check("/orbit/copy", #"{"uniqueId":"next"}"#, 200, #"{"success":true,"changeCount":46}"#)
        await check("/orbit/copy", #"{"uniqueId":"gone"}"#, 400)
        await check("/orbit/copy", #"{"uniqueId":"expired"}"#, 403, expired: true)
        if clipboard.copies != ["ok", "failed", "missingRevision", "next"] {
            errors.append("Unexpected copy attempts: \(clipboard.copies)")
        }

        await check("/orbit/delete", #"{"uniqueIds":["a","b"]}"#, 200, success)
        await check("/orbit/delete", #"{"uniqueIds":["c","failed","notReached"]}"#, 500, failure)
        await check("/orbit/delete", #"{"uniqueIds":["invalid"," "]}"#, 400)
        await check("/orbit/delete", #"{"uniqueIds":["expired"]}"#, 403, expired: true)
        await check("/orbit/delete", #"{"uniqueIds":["closedDuringDelete"]}"#, 403)
        if store.deletions != ["a", "b", "c", "failed"] { errors.append("Unexpected delete attempts: \(store.deletions)") }

        for error in errors { print("FAIL: \(error)") }
        if !errors.isEmpty { exit(1) }
        print("Orbit copy and delete response tests passed")
    }
}

// Stand-ins for application services. Neither the pasteboard nor the history database is used.
private final class NSPasteboard {
    typealias PasteboardType = AppKit.NSPasteboard.PasteboardType
    static let general = NSPasteboard()
    var changeCount = 41
}

private final class ClipboardService {
    static let shared = ClipboardService()
    var copies: [String] = []
    var lastPastedChangeCount: Int?
    func paste(_ item: ClipboardItem, asPlainText: Bool) -> Bool {
        precondition(!asPlainText)
        copies.append(item.uniqueId)
        // An early return can leave the preceding successful write's revision in place.
        guard item.uniqueId != "failed" else { return false }
        let board = NSPasteboard.general
        board.changeCount += 1
        lastPastedChangeCount = item.uniqueId == "missingRevision" ? nil : board.changeCount
        board.changeCount += 1  // Another application writes before Deck sends its response.
        return true
    }
}

private final class DeckDataStore {
    static let shared = DeckDataStore()
    var deletions: [String] = []
    var request: OrbitRequestLifetime?
    func deleteItemByUniqueId(_ id: String, canBeginDeletion: @Sendable () -> Bool) async -> Bool {
        if id == "closedDuringDelete" { request?.close() }
        guard canBeginDeletion() else { return false }
        deletions.append(id)
        return id != "failed"
    }
    func fetchItem(uniqueId: String, loadFullData: Bool) async -> ClipboardItem? {
        precondition(loadFullData)
        return uniqueId == "gone" ? nil : ClipboardItem(uniqueId: uniqueId)
    }
    func fetchRecentItems(limit: Int, types: [String]) async -> [ClipboardItem] { [] }
}

private enum OrbitBridgeAuth {
    static func authorize(headers: [String: String]) -> Bool { true }
    static func ensureTokenReady() { fatalError("The test should not start a listener") }
}

private enum DeckUserDefaults {
    static let storage = UserDefaults()
    static let securityModeEnabled = false
    static let authEveryTime = false
}

private struct SecurityService {
    static let shared = SecurityService()
    nonisolated static let authenticationResetGeneration: UInt64 = 0
    let isRecentlyAuthenticated = false
    func authenticate(reason: String) async -> Bool { fatalError("The test should not prompt") }
}

private struct ClipboardItem {
    enum Kind: String { case text, richText, code, url, image, file, color }
    let uniqueId: String
    let itemType = Kind.text
    let pasteboardType = NSPasteboard.PasteboardType.string
    let timestamp: Int64 = 0
    let isTemporary = false, hasFullData = false
    let appName = "", appPath = "", searchText = ""
    let displayTitle: String? = nil, url: URL? = nil, filePaths: [String]? = nil
    let previewData: Data? = nil, data = Data()
    func previewText(maxCharacters: Int) -> (text: String, truncated: Bool) { ("", false) }
    func displayDescription() -> String { "" }
    func resolvedData() -> Data? { nil }
    static func generatePreviewThumbnailData(from: Data) -> Data? { nil }
}

private extension NSPasteboard.PasteboardType {
    func isImage() -> Bool { false }
}

nonisolated private enum log {
    static func debug(_ message: String) {}
    static func info(_ message: String) {}
    static func error(_ message: String) {}
}
