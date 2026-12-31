// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DataExportService {
    /// Backups are newest first. Index their locations so the writer can read oldest first
    /// without keeping every encoded image or a decoder for the entire document alive.
    nonisolated struct Archive {
        static let version = 1

        struct Entry {
            let uniqueId: String
            fileprivate let file: FileHandle
            fileprivate let range: Range<Int>

            func read() throws -> ExportItem {
                let item = try Archive.decode(ExportItem.self, file: file, range: range)
                guard item.uniqueId == uniqueId else { throw ExportError.invalidFormat }
                return item
            }
        }

        let entries: [Entry]

        private struct Identity: Decodable { let uniqueId: String }
        private struct Header: Decodable {
            struct Placeholder: Decodable {}
            let version: Int
            let exportDate: Date
            let items: [Placeholder]
        }

        static func read(from url: URL) throws -> Archive {
            let file = try FileHandle(forReadingFrom: url)
            var index = Index()
            let page = Int(getpagesize())
            while let block = try autoreleasepool(invoking: { try file.read(upToCount: page) }), !block.isEmpty {
                try index.append(block)
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let header = try decoder.decode(Header.self, from: index.header)
            guard header.version == version, header.items.count == index.ranges.count else {
                throw ExportError.invalidFormat
            }
            let entries = try index.ranges.reversed().map { range in
                try autoreleasepool {
                    let row = try decode(Identity.self, file: file, range: range)
                    return Entry(uniqueId: row.uniqueId, file: file, range: range)
                }
            }
            return Archive(entries: entries)
        }

        private static func decode<T: Decodable>(_ type: T.Type, file: FileHandle, range: Range<Int>) throws -> T {
            try file.seek(toOffset: UInt64(range.lowerBound))
            guard let data = try file.read(upToCount: range.count), data.count == range.count else {
                throw ExportError.invalidFormat
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(type, from: data)
        }

        /// Frame top-level item objects only. JSONDecoder validates both the original rows
        /// and the envelope, with each row replaced by {} and all separators preserved.
        private struct Index {
            var header = Data()
            var ranges: [Range<Int>] = []
            private var offset = 0
            private var depth = 0
            private var quoted = false
            private var escaped = false
            private var keyStart = 0
            private var itemsKey = false
            private var inItems = false
            private var rowStart: Int?

            mutating func append(_ block: Data) throws {
                try block.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    guard let base = bytes.baseAddress else { return }
                    var i = 0
                    while i < bytes.count {
                        if quoted {
                            // Jump across a base64 string. A run of backslashes can cross a block.
                            let end = memchr(base + i, Int32(UInt8(ascii: "\"")), bytes.count - i)
                                .map { base.distance(to: $0) } ?? bytes.count
                            var slash = end
                            while slash > i, bytes[slash - 1] == UInt8(ascii: "\\") { slash -= 1 }
                            escaped = (slash == i && escaped) != ((end - slash) % 2 == 1)
                            if rowStart == nil { header.append(base.assumingMemoryBound(to: UInt8.self) + i, count: end - i) }
                            guard end < bytes.count else { break }
                            i = end + 1
                            if rowStart == nil { header.append(UInt8(ascii: "\"")) }
                            if escaped { escaped = false; continue }
                            quoted = false
                            if depth == 1 {
                                itemsKey = try JSONDecoder().decode(String.self, from: header[keyStart...]) == "items"
                            }
                            continue
                        }
                        let byte = bytes[i]
                        if rowStart == nil { header.append(byte) }
                        switch byte {
                        case UInt8(ascii: "\""):
                            quoted = true
                            if depth == 1 { keyStart = header.count - 1 }
                        case UInt8(ascii: "["):
                            if depth == 1 { inItems = itemsKey }
                            depth += 1
                        case UInt8(ascii: "{"):
                            if inItems, depth == 2 { rowStart = offset + i }
                            depth += 1
                        case UInt8(ascii: "}"), UInt8(ascii: "]"):
                            depth -= 1
                            if depth == 2, let start = rowStart {
                                ranges.append(start..<(offset + i + 1))
                                rowStart = nil
                                header.append(byte)
                            }
                            if depth == 1 { inItems = false }
                        default: break
                        }
                        i += 1
                    }
                }
                offset += block.count
            }
        }
    }
}
