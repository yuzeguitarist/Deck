// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// What Deck and its text recognition worker say to each other. A message is a little-endian length followed
/// by that many bytes.
nonisolated enum OCRWorkerMessage {
    struct Settings: Sendable, Equatable {
        var isFast: Bool
        var usesLanguageCorrection: Bool
        var languages: [String]
        var maxImageDimension: Int
    }

    enum Source: Sendable, Equatable {
        case data(Data)
        /// A path to a picture on disk.
        case file(String)
    }

    struct Outcome: Sendable, Equatable {
        var text: String?
        var problem: String?
    }

    struct Request: Sendable, Equatable {
        var id: UInt32
        var settings: Settings
        var source: Source
    }

    struct Response: Sendable, Equatable {
        var id: UInt32
        var outcome: Outcome
    }

    /// Collects bytes until a whole message has arrived.
    struct Frames {
        private var bytes = Data()

        mutating func append(_ data: Data) {
            bytes.append(data)
        }

        mutating func next() -> Data? {
            guard bytes.count >= 4 else { return nil }
            let length = Int(bytes.prefix(4).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
            guard bytes.count >= 4 + length else { return nil }
            let frame = bytes.subdata(in: bytes.startIndex + 4..<bytes.startIndex + 4 + length)
            bytes.removeSubrange(bytes.startIndex..<bytes.startIndex + 4 + length)
            return frame
        }
    }

    static func encode(_ request: Request) -> Data {
        var body = Writer()
        body.word(request.id)
        body.byte((request.settings.isFast ? 1 : 0) | (request.settings.usesLanguageCorrection ? 2 : 0))
        body.word(UInt32(max(1, request.settings.maxImageDimension)))
        body.word(UInt32(request.settings.languages.count))
        for language in request.settings.languages { body.bytes(Data(language.utf8)) }
        switch request.source {
        case .data(let data):
            body.byte(0)
            body.bytes(data)
        case .file(let path):
            body.byte(1)
            body.bytes(Data(path.utf8))
        }
        return body.framed()
    }

    static func decodeRequest(_ frame: Data) -> Request? {
        var reader = Reader(frame)
        guard let id = reader.word(), let flags = reader.byte(), let dimension = reader.word(),
              let count = reader.word(), count < 64 else { return nil }
        var languages: [String] = []
        for _ in 0..<count {
            guard let language = reader.bytes().flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
            languages.append(language)
        }
        guard let kind = reader.byte(), let payload = reader.bytes() else { return nil }
        let source: Source
        if kind == 0 {
            source = .data(payload)
        } else {
            guard let path = String(data: payload, encoding: .utf8) else { return nil }
            source = .file(path)
        }
        let settings = Settings(
            isFast: flags & 1 != 0, usesLanguageCorrection: flags & 2 != 0, languages: languages, maxImageDimension: Int(dimension)
        )
        return Request(id: id, settings: settings, source: source)
    }

    static func encode(_ response: Response) -> Data {
        var body = Writer()
        body.word(response.id)
        body.optional(response.outcome.text.map { Data($0.utf8) })
        body.optional(response.outcome.problem.map { Data($0.utf8) })
        return body.framed()
    }

    static func decodeResponse(_ frame: Data) -> Response? {
        var reader = Reader(frame)
        guard let id = reader.word(), let rawText = reader.optional(), let rawProblem = reader.optional() else { return nil }
        let text: String?
        if let rawText {
            guard let decoded = String(data: rawText, encoding: .utf8) else { return nil }
            text = decoded
        } else {
            text = nil
        }
        let problem: String?
        if let rawProblem {
            guard let decoded = String(data: rawProblem, encoding: .utf8) else { return nil }
            problem = decoded
        } else {
            problem = nil
        }
        return Response(id: id, outcome: Outcome(text: text, problem: problem))
    }

    private struct Writer {
        /// Reserve the 4-byte little-endian length prefix upfront so `framed()` avoids copying the body.
        private var data = Data(count: 4)

        mutating func word(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }

        mutating func byte(_ value: UInt8) {
            data.append(value)
        }

        mutating func bytes(_ value: Data) {
            word(UInt32(value.count))
            data.append(value)
        }

        /// Absent is written as the largest length.
        mutating func optional(_ value: Data?) {
            if let value { bytes(value) } else { word(.max) }
        }

        consuming func framed() -> Data {
            var framed = data
            let length = UInt32(framed.count - 4).littleEndian
            withUnsafeBytes(of: length) { framed.replaceSubrange(0..<4, with: $0) }
            return framed
        }
    }

    private struct Reader {
        private let data: Data
        private var offset: Int

        init(_ data: Data) {
            self.data = data
            offset = data.startIndex
        }

        mutating func word() -> UInt32? {
            guard offset + 4 <= data.endIndex else { return nil }
            let value = data[offset..<offset + 4].withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
            offset += 4
            return value
        }

        mutating func byte() -> UInt8? {
            guard offset < data.endIndex else { return nil }
            defer { offset += 1 }
            return data[offset]
        }

        mutating func bytes() -> Data? {
            guard let length = word(), offset + Int(length) <= data.endIndex else { return nil }
            defer { offset += Int(length) }
            return data.subdata(in: offset..<offset + Int(length))
        }

        /// Returns `.some(nil)` for an absent value and `nil` for a broken message.
        mutating func optional() -> Data?? {
            guard let length = word() else { return nil }
            if length == .max { return .some(nil) }
            guard offset + Int(length) <= data.endIndex else { return nil }
            defer { offset += Int(length) }
            return .some(data.subdata(in: offset..<offset + Int(length)))
        }
    }
}
