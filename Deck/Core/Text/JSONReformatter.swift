// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Re-lays out JSON text without parsing it into values: keys keep their order, duplicate keys stay,
/// and strings and numbers are copied exactly as written (`1.10`, `1e5`, `12345678901234567890`,
/// `é` and `\/` come out unchanged). Returns nil for text that is not JSON.
enum JSONReformatter {
    /// Indentation grows with the depth, so the output of deeper JSON would grow with its square.
    static let maxPrettyDepth = 1000

    private enum Expect {
        case value, valueOrEnd, keyOrEnd, colon, afterValue, done
    }

    static func reformat(_ text: String, pretty: Bool) -> String? {
        let bytes = Array(text.utf8)
        var index = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count + bytes.count / 2)
        var containers: [UInt8] = []
        var state = Expect.value
        var justOpened = false
        var pendingComma = false

        func lineBreak(depth: Int) {
            output.append(UInt8(ascii: "\n"))
            output.append(contentsOf: repeatElement(UInt8(ascii: " "), count: depth * 2))
        }

        // The separator and indentation that go before the next key or array element. A comma
        // directly before a closing bracket is dropped, as it always has been.
        func beginElement() {
            if pendingComma {
                output.append(UInt8(ascii: ","))
                if pretty { lineBreak(depth: containers.count) }
            } else if justOpened, pretty {
                lineBreak(depth: containers.count)
            }
            pendingComma = false
            justOpened = false
        }

        func close(_ byte: UInt8) -> Bool {
            let opener: UInt8 = byte == UInt8(ascii: "}") ? UInt8(ascii: "{") : UInt8(ascii: "[")
            guard containers.last == opener else { return false }
            containers.removeLast()
            if pretty, !justOpened { lineBreak(depth: containers.count) }
            output.append(byte)
            justOpened = false
            pendingComma = false
            state = containers.isEmpty ? .done : .afterValue
            return true
        }

        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                index += 1
                continue
            }
            switch state {
            case .done:
                return nil
            case .colon:
                guard byte == UInt8(ascii: ":") else { return nil }
                output.append(byte)
                if pretty { output.append(UInt8(ascii: " ")) }
                state = .value
                index += 1
            case .afterValue:
                if byte == UInt8(ascii: ",") {
                    pendingComma = true
                    state = containers.last == UInt8(ascii: "{") ? .keyOrEnd : .valueOrEnd
                    index += 1
                } else if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
                    guard close(byte) else { return nil }
                    index += 1
                } else {
                    return nil
                }
            case .keyOrEnd:
                if byte == UInt8(ascii: "}") {
                    guard close(byte) else { return nil }
                    index += 1
                } else if byte == UInt8(ascii: "\"") {
                    beginElement()
                    guard let end = endOfString(in: bytes, startingAt: index) else { return nil }
                    output.append(contentsOf: bytes[index..<end])
                    index = end
                    state = .colon
                } else {
                    return nil
                }
            case .value, .valueOrEnd:
                if byte == UInt8(ascii: "]"), state == .valueOrEnd {
                    guard close(byte) else { return nil }
                    index += 1
                    continue
                }
                if state == .valueOrEnd { beginElement() }
                if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") {
                    guard !pretty || containers.count < maxPrettyDepth else { return nil }
                    output.append(byte)
                    containers.append(byte)
                    justOpened = true
                    state = byte == UInt8(ascii: "{") ? .keyOrEnd : .valueOrEnd
                    index += 1
                    continue
                }
                let end: Int?
                switch byte {
                case UInt8(ascii: "\""): end = endOfString(in: bytes, startingAt: index)
                case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): end = endOfNumber(in: bytes, startingAt: index)
                case UInt8(ascii: "t"): end = endOfLiteral("true", in: bytes, startingAt: index)
                case UInt8(ascii: "f"): end = endOfLiteral("false", in: bytes, startingAt: index)
                case UInt8(ascii: "n"): end = endOfLiteral("null", in: bytes, startingAt: index)
                default: end = nil
                }
                guard let end else { return nil }
                output.append(contentsOf: bytes[index..<end])
                index = end
                state = containers.isEmpty ? .done : .afterValue
            }
        }
        guard state == .done else { return nil }
        return String(decoding: output, as: UTF8.self)
    }

    /// The index after the closing quote of the string that starts at `start`, or nil if it is not valid JSON.
    private static func endOfString(in bytes: [UInt8], startingAt start: Int) -> Int? {
        var index = start + 1
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\""):
                return index + 1
            case UInt8(ascii: "\\"):
                guard index + 1 < bytes.count else { return nil }
                switch bytes[index + 1] {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"), UInt8(ascii: "b"),
                     UInt8(ascii: "f"), UInt8(ascii: "n"), UInt8(ascii: "r"), UInt8(ascii: "t"):
                    index += 2
                case UInt8(ascii: "u"):
                    guard index + 6 <= bytes.count,
                          bytes[(index + 2)..<(index + 6)].allSatisfy(isHexDigit) else { return nil }
                    index += 6
                default:
                    return nil
                }
            case 0..<0x20:
                return nil
            default:
                index += 1
            }
        }
        return nil
    }

    private static func endOfNumber(in bytes: [UInt8], startingAt start: Int) -> Int? {
        var index = start
        func skipDigits() -> Bool {
            let begin = index
            while index < bytes.count, isDigit(bytes[index]) { index += 1 }
            return index > begin
        }
        if bytes[index] == UInt8(ascii: "-") { index += 1 }
        guard index < bytes.count else { return nil }
        if bytes[index] == UInt8(ascii: "0") {
            index += 1
        } else {
            guard isDigit(bytes[index]), skipDigits() else { return nil }
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
            index += 1
            guard skipDigits() else { return nil }
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
            index += 1
            if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") { index += 1 }
            guard skipDigits() else { return nil }
        }
        return index
    }

    private static func endOfLiteral(_ literal: String, in bytes: [UInt8], startingAt start: Int) -> Int? {
        let end = start + literal.utf8.count
        return end <= bytes.count && bytes[start..<end].elementsEqual(literal.utf8) ? end : nil
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        isDigit(byte) || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "F"))
    }
}
