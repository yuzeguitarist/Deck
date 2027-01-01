// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import CryptoKit

enum TransformType: String, CaseIterable, Identifiable, Codable {
    case jsonFormat = "JSON 格式化"
    case jsonMinify = "JSON 压缩"
    case urlEncode = "URL 编码"
    case urlDecode = "URL 解码"
    case base64Encode = "Base64 编码"
    case base64Decode = "Base64 解码"
    case camelToSnake = "驼峰转下划线"
    case snakeToCamel = "下划线转驼峰"
    case timestampToDate = "时间戳转日期"
    case uppercase = "转大写"
    case lowercase = "转小写"
    case trim = "去除空白"
    case escapeHtml = "HTML 转义"
    case unescapeHtml = "HTML 反转义"
    case md5Hash = "MD5 哈希"
    case lineSort = "行排序"
    case lineDedupe = "行去重"
    case reverseText = "反转文本"
    
    var id: String { rawValue }

    var stableCode: String {
        switch self {
        case .jsonFormat: return "json_format"
        case .jsonMinify: return "json_minify"
        case .urlEncode: return "url_encode"
        case .urlDecode: return "url_decode"
        case .base64Encode: return "base64_encode"
        case .base64Decode: return "base64_decode"
        case .camelToSnake: return "camel_to_snake"
        case .snakeToCamel: return "snake_to_camel"
        case .timestampToDate: return "timestamp_to_date"
        case .uppercase: return "uppercase"
        case .lowercase: return "lowercase"
        case .trim: return "trim"
        case .escapeHtml: return "escape_html"
        case .unescapeHtml: return "unescape_html"
        case .md5Hash: return "md5"
        case .lineSort: return "line_sort"
        case .lineDedupe: return "line_dedupe"
        case .reverseText: return "reverse_text"
        }
    }

    static func fromStableCode(_ code: String) -> TransformType? {
        switch code {
        case "json_format": return .jsonFormat
        case "json_minify": return .jsonMinify
        case "url_encode": return .urlEncode
        case "url_decode": return .urlDecode
        case "base64_encode": return .base64Encode
        case "base64_decode": return .base64Decode
        case "camel_to_snake": return .camelToSnake
        case "snake_to_camel": return .snakeToCamel
        case "timestamp_to_date": return .timestampToDate
        case "uppercase": return .uppercase
        case "lowercase": return .lowercase
        case "trim": return .trim
        case "escape_html": return .escapeHtml
        case "unescape_html": return .unescapeHtml
        case "md5": return .md5Hash
        case "line_sort": return .lineSort
        case "line_dedupe": return .lineDedupe
        case "reverse_text": return .reverseText
        default: return nil
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)

        if let mapped = Self.fromStableCode(value) {
            self = mapped
            return
        }

        if let legacy = TransformType(rawValue: value) {
            self = legacy
            return
        }

        if let mapped = Self.fromStableCode(value.lowercased()) {
            self = mapped
            return
        }

        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown TransformType: \(value)")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(stableCode)
    }
    
    var icon: String {
        switch self {
        case .jsonFormat, .jsonMinify: return "curlybraces"
        case .urlEncode, .urlDecode: return "link"
        case .base64Encode, .base64Decode: return "lock"
        case .camelToSnake, .snakeToCamel: return "textformat"
        case .timestampToDate: return "calendar"
        case .uppercase, .lowercase: return "textformat.size"
        case .trim: return "scissors"
        case .escapeHtml, .unescapeHtml: return "chevron.left.forwardslash.chevron.right"
        case .md5Hash: return "number"
        case .lineSort, .lineDedupe: return "list.number"
        case .reverseText: return "arrow.left.arrow.right"
        }
    }
}

final class TextTransformer {
    static let shared = TextTransformer()
    private init() {}
    
    func transform(_ text: String, type: TransformType) -> String? {
        switch type {
        case .jsonFormat:
            return formatJSON(text)
        case .jsonMinify:
            return minifyJSON(text)
        case .urlEncode:
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=?+")
            return text.addingPercentEncoding(withAllowedCharacters: allowed)
        case .urlDecode:
            return percentDecode(text)
        case .base64Encode:
            return text.data(using: .utf8)?.base64EncodedString()
        case .base64Decode:
            return decodeBase64(text)
        case .camelToSnake:
            return camelToSnake(text)
        case .snakeToCamel:
            return snakeToCamel(text)
        case .timestampToDate:
            return timestampToDate(text)
        case .uppercase:
            return text.uppercased()
        case .lowercase:
            return text.lowercased()
        case .trim:
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .escapeHtml:
            return escapeHTML(text)
        case .unescapeHtml:
            return unescapeHTML(text)
        case .md5Hash:
            return md5(text)
        case .lineSort:
            return sortLines(text)
        case .lineDedupe:
            return dedupeLines(text)
        case .reverseText:
            return String(text.reversed())
        }
    }
    
    // MARK: - JSON

    private func formatJSON(_ text: String) -> String? {
        JSONReformatter.reformat(text, pretty: true)
    }

    private func minifyJSON(_ text: String) -> String? {
        JSONReformatter.reformat(text, pretty: false)
    }

    // MARK: - Base64 and percent-encoding

    /// Accepts the standard and URL-safe alphabets, with or without padding, and ignores spaces and
    /// line breaks. Text that no encoder would produce, or that is not UTF-8, gives nil.
    private func decodeBase64(_ text: String) -> String? {
        if text.isEmpty { return "" }
        var body: [UInt8] = []
        var padding = 0
        for byte in text.utf8 {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0C, 0x0D:
                continue
            case UInt8(ascii: "="):
                padding += 1
                continue
            default:
                break
            }
            guard padding == 0 else { return nil }
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "/"):
                body.append(byte)
            case UInt8(ascii: "-"):
                body.append(UInt8(ascii: "+"))
            case UInt8(ascii: "_"):
                body.append(UInt8(ascii: "/"))
            default:
                return nil
            }
        }
        let remainder = body.count % 4
        guard !body.isEmpty, remainder != 1, padding == 0 || (remainder != 0 && remainder + padding == 4) else { return nil }
        body.append(contentsOf: repeatElement(UInt8(ascii: "="), count: (4 - remainder) % 4))
        let canonical = String(decoding: body, as: UTF8.self)
        // Comparing the re-encoded bytes rejects text whose unused trailing bits are not zero.
        guard let data = Data(base64Encoded: canonical), data.base64EncodedString() == canonical else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Decodes every `%XX` run that is valid UTF-8. A stray `%`, a bad hex pair or a byte that is not
    /// UTF-8 stays as written, so the rest of the text is still decoded.
    private func percentDecode(_ text: String) -> String {
        let bytes = Array(text.utf8)
        guard bytes.contains(UInt8(ascii: "%")) else { return text }
        func hexValue(_ byte: UInt8) -> UInt8? {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
            default: return nil
            }
        }
        func escapedByte(at index: Int) -> UInt8? {
            guard bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count,
                  let high = hexValue(bytes[index + 1]), let low = hexValue(bytes[index + 2]) else { return nil }
            return high << 4 | low
        }

        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            guard escapedByte(at: index) != nil else {
                output.append(bytes[index])
                index += 1
                continue
            }
            var run: [UInt8] = []
            let start = index
            while let byte = index < bytes.count ? escapedByte(at: index) : nil {
                run.append(byte)
                index += 3
            }
            var parser = Unicode.UTF8.ForwardParser()
            var iterator = run.makeIterator()
            var consumed = 0
            parsing: while true {
                switch parser.parseScalar(from: &iterator) {
                case .valid(let scalar):
                    output.append(contentsOf: scalar)
                    consumed += scalar.count
                case .error(let length):
                    let from = start + consumed * 3
                    output.append(contentsOf: bytes[from..<(from + length * 3)])
                    consumed += length
                case .emptyInput:
                    break parsing
                }
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// An underscore goes where a word starts: after a lower-case letter or digit, and before the last
    /// capital of an acronym (`HTTPServer` is `http_server`, not `h_t_t_p_server`).
    private func camelToSnake(_ text: String) -> String {
        let characters = Array(text)
        var result = ""
        for (index, char) in characters.enumerated() {
            guard char.isUppercase else {
                result.append(char)
                continue
            }
            if index > 0 {
                let previous = characters[index - 1]
                let startsWord = previous.isLowercase || previous.isNumber
                let endsAcronym = previous.isUppercase && index + 1 < characters.count && characters[index + 1].isLowercase
                if startsWord || endsAcronym {
                    result += "_"
                }
            }
            result += char.lowercased()
        }
        return result
    }

    /// Works line by line. Empty parts are dropped, and a first word that is all capitals is lowered
    /// (`MAX_RETRY_COUNT` is `maxRetryCount`).
    private func snakeToCamel(_ text: String) -> String {
        let split = LineSplit(text)
        return split.joined(split.lines.map { line in
            let words = line.split(separator: "_")
            guard let first = words.first.map(String.init) else { return line }
            let head = first == first.uppercased() ? first.lowercased() : first
            return head + words.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined()
        })
    }

    // MARK: - Lines

    /// Lines come apart at CRLF, LF or CR. Putting them back together uses the first line break of the
    /// text, and a final line break stays final.
    private struct LineSplit {
        private(set) var lines: [String] = []
        private var terminator: String?
        private var endsWithTerminator = false

        init(_ text: String) {
            let scalars = Array(text.unicodeScalars)
            var current = String.UnicodeScalarView()
            var index = 0
            while index < scalars.count {
                let scalar = scalars[index]
                index += 1
                guard scalar == "\n" || scalar == "\r" else {
                    current.append(scalar)
                    endsWithTerminator = false
                    continue
                }
                var lineBreak = String(scalar)
                if scalar == "\r", index < scalars.count, scalars[index] == "\n" {
                    lineBreak = "\r\n"
                    index += 1
                }
                terminator = terminator ?? lineBreak
                lines.append(String(current))
                current = String.UnicodeScalarView()
                endsWithTerminator = true
            }
            if !endsWithTerminator { lines.append(String(current)) }
        }

        func joined(_ lines: [String]) -> String {
            let separator = terminator ?? "\n"
            return lines.joined(separator: separator) + (endsWithTerminator ? separator : "")
        }
    }

    /// Ignores case and accents; lines that compare equal keep their order.
    private func sortLines(_ text: String) -> String {
        let split = LineSplit(text)
        let keys = split.lines.map { line -> String in
            var key = String.UnicodeScalarView()
            for scalar in line.decomposedStringWithCanonicalMapping.unicodeScalars where !(0x300...0x36F).contains(scalar.value) {
                key.append(scalar)
            }
            return String(key).lowercased()
        }
        let order = split.lines.indices.sorted { keys[$0] == keys[$1] ? $0 < $1 : keys[$0] < keys[$1] }
        return split.joined(order.map { split.lines[$0] })
    }

    private func dedupeLines(_ text: String) -> String {
        let split = LineSplit(text)
        var seen = Set<String>()
        return split.joined(split.lines.filter { seen.insert($0).inserted })
    }

    private func timestampToDate(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let units: [UnitDuration] = [.seconds, .milliseconds]
        // Match the longer symbol first because "ms" also ends in "s".
        let suffix = units.last { trimmed.hasSuffix($0.symbol) }
        let number = trimmed.dropLast(suffix?.symbol.count ?? 0).trimmingCharacters(in: .whitespaces)
        guard let amount = Double(number), amount.isFinite else { return nil }

        // Without a unit, prefer seconds whenever the local date fits yyyy.
        let formatter = Self.threadLocalTimestampFormatter
        for unit in suffix.map({ [$0] }) ?? units {
            let seconds = Measurement(value: amount, unit: unit).converted(to: .seconds).value
            let date = Date(timeIntervalSince1970: seconds)
            let fields = formatter.calendar.dateComponents([.era, .year], from: date)
            if fields.era == 1, let year = fields.year, (1...9999).contains(year) {
                return formatter.string(from: date)
            }
        }
        return nil
    }

    // MARK: - Cached formatters (thread-local)

    private static var threadLocalTimestampFormatter: DateFormatter {
        let key = "com.deck.textTransformer.timestampFormatter"
        if let cached = Thread.current.threadDictionary[key] as? DateFormatter {
            return cached
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        Thread.current.threadDictionary[key] = formatter
        return formatter
    }

    /// Goes scalar by scalar: a bulk replace skips a character that is followed by a combining mark.
    private func escapeHTML(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result.append(contentsOf: "&amp;".unicodeScalars)
            case "<": result.append(contentsOf: "&lt;".unicodeScalars)
            case ">": result.append(contentsOf: "&gt;".unicodeScalars)
            case "\"": result.append(contentsOf: "&quot;".unicodeScalars)
            case "'": result.append(contentsOf: "&#39;".unicodeScalars)
            default: result.append(scalar)
            }
        }
        return String(result)
    }

    /// One pass, so `&amp;lt;` becomes `&lt;` and no further. A reference that is unknown or invalid
    /// stays as written.
    private func unescapeHTML(_ text: String) -> String {
        let bytes = Array(text.utf8)
        guard bytes.contains(UInt8(ascii: "&")) else { return text }
        func isReferenceByte(_ byte: UInt8) -> Bool {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "#"):
                return true
            default:
                return false
            }
        }

        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            guard byte == UInt8(ascii: "&") else {
                output.append(byte)
                continue
            }
            var end = index
            while end < bytes.count, isReferenceByte(bytes[end]) { end += 1 }
            if end < bytes.count, bytes[end] == UInt8(ascii: ";"),
               let scalar = HTMLEntities.scalar(forReferenceBody: bytes[index..<end]) {
                output.append(contentsOf: String(scalar).utf8)
                index = end + 1
            } else {
                output.append(byte)
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    private func md5(_ text: String) -> String? {
        guard let data = text.data(using: .utf8) else { return nil }
        let digest = Insecure.MD5.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
