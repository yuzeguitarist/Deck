// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network

// MARK: - HTTP routing (dispatched via `Task{}` on the NWConnection queue, never preempting MainActor; pull SQL and push INSERT run on the serial DB queue)

enum IOSSyncHTTPConfig {
    static let candidatePorts: [UInt16] = [38191, 38192, 38193, 38194]
}

// MARK: - HTTP connection

nonisolated final class IOSSyncHTTPConnection: @unchecked Sendable {
    private enum ParseResult {
        case needMore
        case request(IOSSyncRequest)
        case invalid(IOSSyncHTTPResponse)
    }

    private struct BinaryPushStream {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let totalLen: Int
        let tempURL: URL
        let fileHandle: FileHandle
        var written: Int
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let maxHeaderBytes: Int
    private let maxBodyBytes: Int
    private let maxBinaryPushBytes: Int
    private let handler: @Sendable (IOSSyncRequest, @escaping @Sendable (IOSSyncHTTPResponse) -> Void) -> Void
    private let onFinish: (() -> Void)?
    private var buffer = Data()
    private var binaryStream: BinaryPushStream?
    private var hasResponded = false
    private var didFinish = false

    private var maxBufferedBytes: Int { maxHeaderBytes + max(maxBodyBytes, maxBinaryPushBytes) }

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        maxHeaderBytes: Int,
        maxBodyBytes: Int,
        maxBinaryPushBytes: Int,
        handler: @escaping @Sendable (IOSSyncRequest, @escaping @Sendable (IOSSyncHTTPResponse) -> Void) -> Void,
        onFinish: (() -> Void)? = nil
    ) {
        self.connection = connection
        self.queue = queue
        self.maxHeaderBytes = maxHeaderBytes
        self.maxBodyBytes = maxBodyBytes
        self.maxBinaryPushBytes = maxBinaryPushBytes
        self.handler = handler
        self.onFinish = onFinish
    }

    func startReceiving() {
        connection.start(queue: queue)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                self.abortBinaryStreamDeletingFile()
                self.finish()
                return
            }

            if var stream = self.binaryStream {
                let chunk = data ?? Data()
                if chunk.isEmpty {
                    if isComplete {
                        if stream.written == stream.totalLen {
                            try? stream.fileHandle.close()
                            self.binaryStream = nil
                            let req = IOSSyncRequest(
                                method: stream.method,
                                path: stream.path,
                                query: stream.query,
                                headers: stream.headers,
                                body: Data(),
                                bodyFileURL: stream.tempURL
                            )
                            self.deliver(req)
                        } else {
                            self.abortBinaryStreamDeletingFile()
                            self.sendResponse(.badRequestPlain("Incomplete request"))
                        }
                    } else {
                        self.receive()
                    }
                    return
                }
                do {
                    try stream.fileHandle.write(contentsOf: chunk)
                } catch {
                    self.abortBinaryStreamDeletingFile()
                    self.sendResponse(.badRequestPlain("Write failed"))
                    return
                }
                stream.written += chunk.count
                if stream.written > stream.totalLen {
                    self.abortBinaryStreamDeletingFile()
                    self.sendResponse(.badRequestPlain("Bad content length"))
                    return
                }
                if stream.written == stream.totalLen {
                    try? stream.fileHandle.close()
                    self.binaryStream = nil
                    let req = IOSSyncRequest(
                        method: stream.method,
                        path: stream.path,
                        query: stream.query,
                        headers: stream.headers,
                        body: Data(),
                        bodyFileURL: stream.tempURL
                    )
                    self.deliver(req)
                    return
                }
                self.binaryStream = stream
                if isComplete {
                    self.abortBinaryStreamDeletingFile()
                    self.sendResponse(.badRequestPlain("Incomplete request"))
                } else {
                    self.receive()
                }
                return
            }

            if let data, !data.isEmpty { buffer.append(data) }

            switch parseRequest() {
            case .needMore:
                if isComplete {
                    sendResponse(.badRequestPlain("Incomplete request"))
                } else {
                    receive()
                }
            case .request(let req):
                deliver(req)
            case .invalid(let res):
                sendResponse(res)
            }
        }
    }

    private func deliver(_ req: IOSSyncRequest) {
        handler(req) { [weak self] res in
            guard let self else { return }
            self.queue.async { [weak self] in
                self?.sendResponse(res)
            }
        }
    }

    private func abortBinaryStreamDeletingFile() {
        if let s = binaryStream {
            try? s.fileHandle.close()
            if FileManager.default.fileExists(atPath: s.tempURL.path) {
                try? FileManager.default.removeItem(at: s.tempURL)
            }
        }
        binaryStream = nil
    }

    private func parseRequest() -> ParseResult {
        if buffer.count > maxBufferedBytes {
            return .invalid(.badRequestPlain("Payload too large"))
        }
        guard let headerEnd = findHeaderEnd(buffer) else {
            return buffer.count > maxHeaderBytes ? .invalid(.badRequestPlain("Headers too large")) : .needMore
        }
        let headerData = buffer.subdata(in: 0..<headerEnd.headerEnd)
        let headerText = String(decoding: headerData, as: UTF8.self)
        let lines = headerText.split(whereSeparator: \.isNewline)
        guard let first = lines.first else { return .invalid(.badRequestPlain("Bad request")) }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return .invalid(.badRequestPlain("Bad request")) }
        let method = String(parts[0])
        let target = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let idx = line.firstIndex(of: ":") else { continue }
            let key = line[..<idx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = line[line.index(after: idx)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if headers[key] == nil { headers[key] = val }
        }

        let (path, query) = parsePathAndQuery(target)
        let bodyStart = headerEnd.bodyStart

        if method.uppercased() == "POST", path == "/ios-sync/v1/binary/push" {
            guard let lengthStr = headers["content-length"],
                  let len = Int(lengthStr),
                  len > 0,
                  len <= maxBinaryPushBytes else {
                return .invalid(.badRequestPlain("Bad content length"))
            }
            guard iosSyncAuthenticateHeaders(headers) else {
                let body = IOSSyncBinaryPushJSONResponse(
                    ok: false,
                    empty: false,
                    error: "invalid_pairing",
                    message: iosSyncShortcutUserMessage(for: "invalid_pairing"),
                    itemId: nil,
                    itemType: nil,
                    fileName: nil
                )
                return .invalid(.okJSON(body))
            }

            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("deck-ios-binary-\(UUID().uuidString).upload", isDirectory: false)
            guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else {
                return .invalid(.badRequestPlain("Cannot create temp file"))
            }
            guard let fh = try? FileHandle(forWritingTo: tmp) else {
                try? FileManager.default.removeItem(at: tmp)
                return .invalid(.badRequestPlain("Cannot open temp file"))
            }

            let available = max(0, buffer.count - bodyStart)
            let toWrite = min(len, available)
            if toWrite > 0 {
                let chunk = buffer.subdata(in: bodyStart..<(bodyStart + toWrite))
                do {
                    try fh.write(contentsOf: chunk)
                } catch {
                    try? fh.close()
                    try? FileManager.default.removeItem(at: tmp)
                    return .invalid(.badRequestPlain("Write failed"))
                }
            }

            buffer.removeAll(keepingCapacity: false)

            if toWrite == len {
                try? fh.close()
                return .request(IOSSyncRequest(
                    method: method,
                    path: path,
                    query: query,
                    headers: headers,
                    body: Data(),
                    bodyFileURL: tmp
                ))
            }

            binaryStream = BinaryPushStream(
                method: method,
                path: path,
                query: query,
                headers: headers,
                totalLen: len,
                tempURL: tmp,
                fileHandle: fh,
                written: toWrite
            )
            return .needMore
        }

        if headers["content-length"] == nil {
            return .request(IOSSyncRequest(
                method: method,
                path: path,
                query: query,
                headers: headers,
                body: Data(),
                bodyFileURL: nil
            ))
        }
        guard let lengthStr = headers["content-length"],
              let len = Int(lengthStr),
              len >= 0,
              len <= maxBodyBytes else {
            return .invalid(.badRequestPlain("Bad content length"))
        }
        let end = bodyStart + len
        guard buffer.count >= end else { return .needMore }
        let body = buffer.subdata(in: bodyStart..<end)
        return .request(IOSSyncRequest(
            method: method,
            path: path,
            query: query,
            headers: headers,
            body: body,
            bodyFileURL: nil
        ))
    }

    private struct HeaderDelim {
        let headerEnd: Int
        let bodyStart: Int
    }

    private func findHeaderEnd(_ data: Data) -> HeaderDelim? {
        if let r = data.range(of: Data([13, 10, 13, 10])) {
            return HeaderDelim(headerEnd: r.lowerBound, bodyStart: r.upperBound)
        }
        if let r = data.range(of: Data([10, 10])) {
            return HeaderDelim(headerEnd: r.lowerBound, bodyStart: r.upperBound)
        }
        return nil
    }

    private func parsePathAndQuery(_ target: String) -> (String, [String: String]) {
        guard let c = URLComponents(string: "http://stub\(target)") else { return (target, [:]) }
        let path = c.path.isEmpty ? "/" : c.path
        var q: [String: String] = [:]
        for item in c.queryItems ?? [] {
            if let v = item.value, q[item.name] == nil { q[item.name] = v }
        }
        return (path, q)
    }

    private func sendResponse(_ response: IOSSyncHTTPResponse) {
        guard !hasResponded else { return }
        hasResponded = true
        abortBinaryStreamDeletingFile()
        var headers = response.headers
        headers["Content-Length"] = "\(response.body.count)"
        headers["Connection"] = "close"
        var lines = "HTTP/1.1 \(response.statusCode) \(response.reason)\r\n"
        for (k, v) in headers {
            lines += "\(k): \(v)\r\n"
        }
        lines += "\r\n"
        var data = Data(lines.utf8)
        data.append(response.body)
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            self?.finish()
        })
    }

    func cancel() { finish() }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        abortBinaryStreamDeletingFile()
        connection.cancel()
        onFinish?()
    }
}
