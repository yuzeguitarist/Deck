// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

// MARK: - HTTP helpers (local mirror of CLIBridgeService subset)

struct IOSSyncRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data
    /// Temp file written by the streaming receive of `POST /ios-sync/v1/binary/push` (delete after processing).
    let bodyFileURL: URL?
}

nonisolated struct IOSSyncHTTPResponse: Sendable {
    let statusCode: Int
    let reason: String
    let headers: [String: String]
    let body: Data

    static func okJSON(_ encodable: some Encodable) -> IOSSyncHTTPResponse {
        let body = (try? JSONEncoder().encode(encodable)) ?? Data("{}".utf8)
        return IOSSyncHTTPResponse(
            statusCode: 200,
            reason: "OK",
            headers: ["Content-Type": "application/json; charset=utf-8"],
            body: body
        )
    }

    static func okPlainText(_ text: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 200,
            reason: "OK",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(text.utf8)
        )
    }

    static func noContent() -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(statusCode: 204, reason: "No Content", headers: [:], body: Data())
    }

    static func unauthorizedPlain(_ message: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 401,
            reason: "Unauthorized",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func badRequestPlain(_ message: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 400,
            reason: "Bad Request",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func lockedPlain(_ message: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 423,
            reason: "Locked",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func notFound() -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 404,
            reason: "Not Found",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data("Not Found".utf8)
        )
    }

    static func methodNotAllowed() -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 405,
            reason: "Method Not Allowed",
            headers: [
                "Content-Type": "text/plain; charset=utf-8",
                "Allow": "GET, POST"
            ],
            body: Data("Method Not Allowed".utf8)
        )
    }

    static func shortcutDownload(_ data: Data) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 200,
            reason: "OK",
            headers: [
                "Content-Type": "application/x-shortcut",
                "Content-Disposition": "attachment; filename=\"Deck iOS Sync.shortcut\""
            ],
            body: data
        )
    }

    static func okBinary(data: Data, contentType: String, contentDisposition: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 200,
            reason: "OK",
            headers: [
                "Content-Type": contentType,
                "Content-Disposition": contentDisposition
            ],
            body: data
        )
    }

    static func gonePlain(_ message: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 410,
            reason: "Gone",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

}

// MARK: - JSON DTOs

struct IOSSyncPairingBody: Decodable {
    let pairingCode: String?
}

struct IOSSyncPushJSONBody: Decodable {
    let pairingCode: String?
    let text: String?
}

struct IOSSyncPushJSONResponse: Encodable {
    let ok: Bool
    let itemId: Int64?
    let error: String?
}

/// JSON envelope for Pull/Push responses that are not `text/plain`; parsed by iOS Shortcuts and script clients (`nil` fields are omitted from JSON so Shortcuts can branch on whether a value exists).
/// `POST /ios-sync/v1/item/pull` response (parsed by key in Shortcuts; `nil` is omitted from JSON).
struct IOSSyncItemPullJSONResponse: Encodable {
    let ok: Bool
    let empty: Bool
    let itemKind: String?
    let text: String?
    let fileName: String?
    let mimeType: String?
    let downloadToken: String?
    let error: String?
    let message: String?

    enum CodingKeys: String, CodingKey {
        case ok, empty, itemKind, text, fileName, mimeType, downloadToken, error, message
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ok, forKey: .ok)
        try c.encode(empty, forKey: .empty)
        try c.encodeIfPresent(itemKind, forKey: .itemKind)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(fileName, forKey: .fileName)
        try c.encodeIfPresent(mimeType, forKey: .mimeType)
        try c.encodeIfPresent(downloadToken, forKey: .downloadToken)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(message, forKey: .message)
    }
}

/// `POST /ios-sync/v1/binary/push` response.
nonisolated struct IOSSyncBinaryPushJSONResponse: Encodable {
    let ok: Bool
    let empty: Bool
    let error: String?
    let message: String?
    let itemId: Int64?
    let itemType: String?
    let fileName: String?

    enum CodingKeys: String, CodingKey {
        case ok, empty, error, message, itemId, itemType, fileName
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ok, forKey: .ok)
        try c.encode(empty, forKey: .empty)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(message, forKey: .message)
        try c.encodeIfPresent(itemId, forKey: .itemId)
        try c.encodeIfPresent(itemType, forKey: .itemType)
        try c.encodeIfPresent(fileName, forKey: .fileName)
    }
}

struct IOSSyncShortcutJSONEnvelope: Encodable {
    let ok: Bool
    let empty: Bool
    let text: String?
    let error: String?
    let message: String?
    let itemId: Int64?

    enum CodingKeys: String, CodingKey {
        case ok, empty, text, error, message, itemId
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ok, forKey: .ok)
        try c.encode(empty, forKey: .empty)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(message, forKey: .message)
        try c.encodeIfPresent(itemId, forKey: .itemId)
    }
}
