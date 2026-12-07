// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network

nonisolated final class CLIBridgeConnection: @unchecked Sendable {
    private enum ParseResult {
        case needMore
        case request(CLIBridgeRequest)
        case invalid(CLIBridgeResponse)
    }

    private struct LineBreak {
        let lineEnd: Int
        let nextIndex: Int
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let maxHeaderBytes: Int
    private let maxBodyBytes: Int
    private let requestHandler: @Sendable (CLIBridgeRequest, @escaping @Sendable (CLIBridgeResponse) -> Void) -> Void
    private let onFinish: (@Sendable () -> Void)?
    private var buffer = Data()
    private var hasResponded = false
    private var didFinish = false

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        maxHeaderBytes: Int,
        maxBodyBytes: Int,
        requestHandler: @escaping @Sendable (CLIBridgeRequest, @escaping @Sendable (CLIBridgeResponse) -> Void) -> Void,
        onFinish: (@Sendable () -> Void)? = nil
    ) {
        self.connection = connection
        self.queue = queue
        self.maxHeaderBytes = maxHeaderBytes
        self.maxBodyBytes = maxBodyBytes
        self.requestHandler = requestHandler
        self.onFinish = onFinish
    }

    func start() {
        connection.start(queue: queue)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            if let data {
                buffer.append(data)
            }

            if let error {
                log.debug("CLI Bridge connection error: \(error)")
                finish()
                return
            }

            switch parseRequest() {
            case .needMore:
                if isComplete {
                    sendResponse(.badRequest("Incomplete request"))
                } else {
                    receive()
                }
            case .request(let request):
                requestHandler(request) { [weak self] response in
                    guard let self else { return }
                    self.queue.async { [weak self] in
                        self?.sendResponse(response)
                    }
                }
            case .invalid(let response):
                sendResponse(response)
            }
        }
    }

    private func parseRequest() -> ParseResult {
        if buffer.count > maxHeaderBytes + maxBodyBytes {
            return .invalid(.payloadTooLarge())
        }

        guard let headerInfo = headerDelimiter(in: buffer) else {
            if buffer.count > maxHeaderBytes {
                return .invalid(.payloadTooLarge())
            }
            return .needMore
        }

        let headerData = buffer.subdata(in: 0..<headerInfo.headerEnd)
        let headerString = String(decoding: headerData, as: UTF8.self)
        let lines = headerString.split(whereSeparator: \.isNewline)

        guard let requestLine = lines.first else {
            return .invalid(.badRequest("Missing request line"))
        }

        let requestParts = requestLine.split(separator: " ")
        guard requestParts.count >= 2 else {
            return .invalid(.badRequest("Invalid request line"))
        }

        let method = String(requestParts[0])
        let target = String(requestParts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            headers[key] = value
        }

        let bodyStart = headerInfo.bodyStart
        let bodyResult = parseBody(from: bodyStart, headers: headers)
        switch bodyResult {
        case .needMore:
            return .needMore
        case .invalid(let response):
            return .invalid(response)
        case .body(let body):
            let (path, query) = parsePathAndQuery(target)
            let request = CLIBridgeRequest(
                method: method,
                path: path,
                query: query,
                headers: headers,
                body: body
            )
            return .request(request)
        }
    }

    private enum BodyParseResult {
        case needMore
        case body(Data)
        case invalid(CLIBridgeResponse)
    }

    private func parseBody(from start: Int, headers: [String: String]) -> BodyParseResult {
        let transferEncoding = headers["transfer-encoding"]?.lowercased() ?? ""
        if transferEncoding.contains("chunked") {
            let result = parseChunkedBody(from: start)
            switch result {
            case .complete(let body):
                return .body(body)
            case .needMore:
                return .needMore
            case .invalid:
                return .invalid(.badRequest("Invalid chunked body"))
            case .tooLarge:
                return .invalid(.payloadTooLarge())
            }
        }

        if let lengthString = headers["content-length"],
           let length = Int(lengthString) {
            guard length >= 0 else { return .invalid(.badRequest("Invalid content length")) }
            guard length <= maxBodyBytes else { return .invalid(.payloadTooLarge()) }
            let end = start + length
            guard buffer.count >= end else { return .needMore }
            let body = buffer.subdata(in: start..<end)
            return .body(body)
        }

        return .body(Data())
    }

    private enum ChunkParseResult {
        case complete(Data)
        case needMore
        case invalid
        case tooLarge
    }

    private func parseChunkedBody(from start: Int) -> ChunkParseResult {
        var index = start
        var body = Data()

        while true {
            guard let lineBreak = findLineBreak(from: index) else { return .needMore }
            let lineData = buffer.subdata(in: index..<lineBreak.lineEnd)
            let line = String(decoding: lineData, as: UTF8.self)
            let sizeToken = line.split(separator: ";", maxSplits: 1).first ?? ""
            guard let size = Int(sizeToken.trimmingCharacters(in: .whitespacesAndNewlines), radix: 16) else {
                return .invalid
            }

            index = lineBreak.nextIndex

            if size == 0 {
                while true {
                    guard let trailerLine = findLineBreak(from: index) else { return .needMore }
                    if trailerLine.lineEnd == index {
                        return .complete(body)
                    }
                    index = trailerLine.nextIndex
                }
            }

            let dataEnd = index + size
            guard buffer.count >= dataEnd else { return .needMore }
            body.append(buffer.subdata(in: index..<dataEnd))
            if body.count > maxBodyBytes { return .tooLarge }
            index = dataEnd

            guard let nextIndex = consumeLineBreak(from: index) else { return .needMore }
            index = nextIndex
        }
    }

    private func headerDelimiter(in data: Data) -> (headerEnd: Int, bodyStart: Int)? {
        if let range = data.range(of: Data([13, 10, 13, 10])) {
            return (range.lowerBound, range.upperBound)
        }
        if let range = data.range(of: Data([10, 10])) {
            return (range.lowerBound, range.upperBound)
        }
        return nil
    }

    private func findLineBreak(from index: Int) -> LineBreak? {
        guard index < buffer.count else { return nil }
        guard let nlIndex = buffer[index...].firstIndex(of: 0x0A) else { return nil }
        let lineEnd = nlIndex > index && buffer[nlIndex - 1] == 0x0D ? nlIndex - 1 : nlIndex
        return LineBreak(lineEnd: lineEnd, nextIndex: nlIndex + 1)
    }

    private func consumeLineBreak(from index: Int) -> Int? {
        guard index < buffer.count else { return nil }
        let byte = buffer[index]
        if byte == 0x0A {
            return index + 1
        }
        if byte == 0x0D {
            guard index + 1 < buffer.count else { return nil }
            guard buffer[index + 1] == 0x0A else { return nil }
            return index + 2
        }
        return nil
    }

    private func parsePathAndQuery(_ target: String) -> (String, [String: String]) {
        guard let components = URLComponents(string: "http://localhost\(target)") else {
            return (target, [:])
        }
        let path = components.path.isEmpty ? "/" : components.path
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            guard let value = item.value else { continue }
            if query[item.name] == nil {
                query[item.name] = value
            }
        }
        return (path, query)
    }

    private func sendResponse(_ response: CLIBridgeResponse) {
        guard !hasResponded else { return }
        hasResponded = true

        var headers = response.headers
        headers["Content-Length"] = "\(response.body.count)"
        headers["Connection"] = "close"

        var headerLines = "HTTP/1.1 \(response.statusCode) \(response.reason)\r\n"
        for (key, value) in headers {
            headerLines += "\(key): \(value)\r\n"
        }
        headerLines += "\r\n"

        var data = Data(headerLines.utf8)
        data.append(response.body)

        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            self?.finish()
        })
    }

    func cancel() {
        queue.async { [weak self] in
            self?.finish()
        }
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        connection.cancel()
        onFinish?()
    }
}
