// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Inline Markdown: a text cut into runs of one style each. Emphasis follows CommonMark's delimiter
/// runs, except that `*` only looks at white space around it, so that `**“重点”**是` works in text
/// without spaces between words.
nonisolated enum MarkdownInline {
    struct Traits: OptionSet, Hashable, Sendable {
        let rawValue: Int

        static let strong = Traits(rawValue: 1)
        static let emphasis = Traits(rawValue: 2)
        static let code = Traits(rawValue: 4)
        static let strikethrough = Traits(rawValue: 8)
    }

    struct Run: Equatable, Sendable {
        var text: String
        var traits: Traits = []
        var link: String?
        /// The text is a formula in TeX.
        var isMath = false
    }

    /// - Parameters:
    ///   - linksAddresses: Whether web addresses in the text become links.
    ///   - isUnfinished: Whether more text will follow. Styles that are not closed yet then run to the
    ///     end, and syntax that says nothing yet is left out, so no marker is ever seen as text.
    static func runs(in text: String, linksAddresses: Bool = false, isUnfinished: Bool = false) -> [Run] {
        guard text.utf8.contains(where: isTrigger) || (linksAddresses && text.contains("://")) else {
            return text.isEmpty ? [] : [Run(text: text)]
        }
        var parser = Parser(text: text, linksAddresses: linksAddresses, isUnfinished: isUnfinished)
        return parser.parse()
    }

    /// The address of a link, when it leads to the web or to mail and not to something on this Mac.
    static func address(of link: String) -> URL? {
        guard let address = URL(string: link), ["http", "https", "mailto"].contains(address.scheme?.lowercased()) else { return nil }
        return address
    }

    private static func isTrigger(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "`"), UInt8(ascii: "["), UInt8(ascii: "~"),
             UInt8(ascii: "$"), UInt8(ascii: "\\"), UInt8(ascii: "<"), UInt8(ascii: "&"):
            return true
        default:
            return false
        }
    }

    // MARK: - Parsing

    private struct Delimiter {
        let marker: Character
        var count: Int
        let canOpen: Bool
        let canClose: Bool
        /// Set when a pair around it was found: what is left of it is text.
        var isSpent = false
    }

    private struct Node {
        var run: Run
        var delimiter: Delimiter?
    }

    private struct Parser {
        let text: String
        let linksAddresses: Bool
        let isUnfinished: Bool
        var nodes: [Node] = []
        var pending = ""

        mutating func parse() -> [Run] {
            var index = text.startIndex
            while index < text.endIndex {
                guard let next = consume(at: index) else { break }
                index = next
            }
            flush()
            if isUnfinished { dropLastDelimiter() }
            matchDelimiters()
            return merged()
        }

        /// Takes what starts at `index` and returns where it ends; nil when the rest is held back.
        private mutating func consume(at index: String.Index) -> String.Index? {
            let character = text[index]
            switch character {
            case "`":
                return consumeCode(at: index)
            case "\\", "$":
                if let math = LaTeXPreviewRenderer.parseInlineMath(in: text, at: index)
                    ?? LaTeXPreviewRenderer.parseBareInlineMathCommand(in: text, at: index) {
                    flush()
                    nodes.append(Node(run: Run(text: math.expression, isMath: true)))
                    return math.endIndex
                }
                let next = text.index(after: index)
                if character == "\\" {
                    guard next < text.endIndex else {
                        if isUnfinished { return nil }
                        break
                    }
                    if Self.isPunctuation(text[next]) {
                        pending.append(text[next])
                        return text.index(after: next)
                    }
                }
            case "*", "_", "~":
                return consumeDelimiter(at: index)
            case "!":
                let next = text.index(after: index)
                if next < text.endIndex, text[next] == "[" { return consumeLink(at: next, start: index) }
            case "[":
                return consumeLink(at: index, start: index)
            case "<":
                return consumeTag(at: index)
            case "&":
                if let (decoded, end) = entity(at: index) {
                    pending += decoded
                    return end
                }
            case "h" where linksAddresses:
                if let end = addressEnd(from: index) {
                    flush()
                    let address = String(text[index..<end])
                    nodes.append(Node(run: Run(text: address, link: address)))
                    return end
                }
            default:
                break
            }
            pending.append(character)
            return text.index(after: index)
        }

        private mutating func flush() {
            guard !pending.isEmpty else { return }
            nodes.append(Node(run: Run(text: pending)))
            pending = ""
        }

        private func endOfRun(of character: Character, from index: String.Index) -> String.Index {
            var end = index
            while end < text.endIndex, text[end] == character { end = text.index(after: end) }
            return end
        }

        private mutating func consumeCode(at index: String.Index) -> String.Index? {
            let contentStart = endOfRun(of: "`", from: index)
            let length = text.distance(from: index, to: contentStart)
            var cursor = contentStart
            while cursor < text.endIndex {
                guard text[cursor] == "`" else {
                    cursor = text.index(after: cursor)
                    continue
                }
                let end = endOfRun(of: "`", from: cursor)
                if text.distance(from: cursor, to: end) == length {
                    appendCode(text[contentStart..<cursor])
                    return end
                }
                cursor = end
            }
            guard isUnfinished else {
                pending += text[index..<contentStart]
                return contentStart
            }
            var content = text[contentStart...]
            while content.last == "`" { content.removeLast() }
            appendCode(content)
            return nil
        }

        private mutating func appendCode(_ content: Substring) {
            guard !content.isEmpty else { return }
            flush()
            var code = content.replacing("\n", with: " ")
            // `` ` `` is a backtick: one space on each side belongs to the syntax.
            if code.count > 2, code.first == " ", code.last == " ", code.contains(where: { $0 != " " }) {
                code = code.dropFirst().dropLast()
            }
            nodes.append(Node(run: Run(text: String(code), traits: .code)))
        }

        private mutating func consumeDelimiter(at index: String.Index) -> String.Index? {
            let marker = text[index]
            let end = endOfRun(of: marker, from: index)
            let count = text.distance(from: index, to: end)
            guard marker != "~" || count == 2 else {
                // A single ~ means "about" far more often than it strikes anything out.
                if marker == "~", isUnfinished, end == text.endIndex, count < 2 { return nil }
                pending += text[index..<end]
                return end
            }
            let before = index > text.startIndex ? text[text.index(before: index)] : " "
            let after = end < text.endIndex ? text[end] : " "
            var canOpen = !after.isWhitespace
            var canClose = !before.isWhitespace
            if marker == "_" {
                // Not inside a word: snake_case stays as it is.
                canOpen = canOpen && !(before.isLetter || before.isNumber)
                canClose = canClose && !(after.isLetter || after.isNumber)
            }
            flush()
            nodes.append(Node(
                run: Run(text: ""),
                delimiter: Delimiter(marker: marker, count: count, canOpen: canOpen, canClose: canClose)
            ))
            return end
        }

        // MARK: Links

        private mutating func consumeLink(at bracket: String.Index, start: String.Index) -> String.Index? {
            let labelStart = text.index(after: bracket)
            let limit = 300
            var depth = 1
            var scanned = 0
            var cursor = labelStart
            while cursor < text.endIndex, scanned < limit {
                switch text[cursor] {
                case "\\":
                    cursor = text.index(after: cursor)
                    if cursor == text.endIndex { break }
                case "[": depth += 1
                case "]": depth -= 1
                default: break
                }
                if depth == 0 || cursor == text.endIndex { break }
                cursor = text.index(after: cursor)
                scanned += 1
            }
            if cursor < text.endIndex, depth == 0 {
                let afterLabel = text.index(after: cursor)
                if afterLabel == text.endIndex {
                    if isUnfinished { return nil }
                } else if text[afterLabel] == "(" {
                    if let (target, end) = linkTarget(at: afterLabel) {
                        appendLink(label: text[labelStart..<cursor], target: target)
                        return end
                    }
                    if isUnfinished, text.distance(from: afterLabel, to: text.endIndex) < 2_000,
                       !text[afterLabel...].contains(where: \.isNewline) { return nil }
                }
            } else if isUnfinished, scanned < limit, !text[labelStart...].contains(where: \.isNewline) {
                return nil
            }
            pending += text[start...bracket]
            return labelStart
        }

        private func linkTarget(at paren: String.Index) -> (target: String, end: String.Index)? {
            var cursor = text.index(after: paren)
            let start = cursor
            var depth = 1
            var scanned = 0
            while cursor < text.endIndex, scanned < 2_048 {
                let character = text[cursor]
                if character == "(" { depth += 1 }
                if character == ")" { depth -= 1 }
                if character.isNewline { return nil }
                if depth == 0 {
                    var target = text[start..<cursor].trimmingPrefix(while: \.isWhitespace)
                    // [label](address "title")
                    if let space = target.firstIndex(where: \.isWhitespace) { target = target[..<space] }
                    if target.first == "<", target.last == ">" { target = target.dropFirst().dropLast() }
                    return target.isEmpty ? nil : (String(target), text.index(after: cursor))
                }
                cursor = text.index(after: cursor)
                scanned += 1
            }
            return nil
        }

        private mutating func appendLink(label: Substring, target: String) {
            flush()
            let inner = MarkdownInline.runs(in: String(label))
            for run in inner.isEmpty ? [Run(text: target)] : inner {
                var linked = run
                linked.link = target
                nodes.append(Node(run: linked))
            }
        }

        private mutating func consumeTag(at index: String.Index) -> String.Index? {
            let rest = text[index...]
            if let close = rest.prefix(2_048).firstIndex(of: ">") {
                let content = text[text.index(after: index)..<close]
                let end = text.index(after: close)
                if content.hasPrefix("http://") || content.hasPrefix("https://"), !content.contains(where: \.isWhitespace) {
                    flush()
                    nodes.append(Node(run: Run(text: String(content), link: String(content))))
                    return end
                }
                let name = content.lowercased().filter { !$0.isWhitespace && $0 != "/" }
                if name == "br" {
                    pending.append("\n")
                    return end
                }
            } else if isUnfinished {
                let start = String(rest.prefix(8)).lowercased()
                if ["<http://", "<https://", "<br>", "<br/>", "<br />"].contains(where: { $0.hasPrefix(start) || start.hasPrefix("<http") }) {
                    return nil
                }
            }
            pending.append("<")
            return text.index(after: index)
        }

        private func entity(at index: String.Index) -> (String, String.Index)? {
            let known: [(String, String)] = [
                ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", "\u{A0}")
            ]
            let rest = text[index...]
            guard let match = known.first(where: { rest.hasPrefix($0.0) }) else { return nil }
            return (match.1, text.index(index, offsetBy: match.0.count))
        }

        /// The end of a web address that starts at `index`. Addresses end at white space, quotes and
        /// anything outside ASCII, and do not take the punctuation of the sentence with them.
        private func addressEnd(from index: String.Index) -> String.Index? {
            let rest = text[index...]
            guard rest.hasPrefix("https://") || rest.hasPrefix("http://") else { return nil }
            if index > text.startIndex {
                let before = text[text.index(before: index)]
                guard !before.isASCII || !(before.isLetter || before.isNumber) else { return nil }
            }
            let body = rest.index(rest.firstRange(of: "://")!.lowerBound, offsetBy: 3)
            var end = body
            while end < text.endIndex {
                let character = text[end]
                guard character.isASCII, !character.isWhitespace, !"<>\"`*|".contains(character) else { break }
                end = text.index(after: end)
            }
            while end > body {
                let last = text.index(before: end)
                let character = text[last]
                if ".,;:!?'".contains(character) {
                    end = last
                } else if character == ")" || character == "]" {
                    let opening: Character = character == ")" ? "(" : "["
                    let address = text[index..<end]
                    guard address.count(where: { $0 == character }) > address.count(where: { $0 == opening }) else { break }
                    end = last
                } else {
                    break
                }
            }
            return end > body ? end : nil
        }

        private static func isPunctuation(_ character: Character) -> Bool {
            guard let ascii = character.asciiValue else { return false }
            return (33...47).contains(ascii) || (58...64).contains(ascii) || (91...96).contains(ascii) || (123...126).contains(ascii)
        }

        // MARK: Emphasis

        /// Delimiters at the very end are half of something: they open what is still to come, or
        /// close what is open until then anyway.
        private mutating func dropLastDelimiter() {
            while nodes.last?.delimiter != nil { nodes.removeLast() }
        }

        /// CommonMark's "process emphasis", over the nodes.
        private mutating func matchDelimiters() {
            var delimiters = nodes.indices.filter { nodes[$0].delimiter != nil }
            // Below this position there is no opener for a marker, length class and kind of closer.
            var bottoms: [Character: [Int]] = [:]
            var position = 0
            while position < delimiters.count {
                let closerIndex = delimiters[position]
                guard let closer = nodes[closerIndex].delimiter, closer.canClose, closer.count > 0 else {
                    position += 1
                    continue
                }
                let kind = (closer.canOpen ? 3 : 0) + closer.count % 3
                let bottom = bottoms[closer.marker]?[kind] ?? 0
                var opener: Int?
                var candidate = position - 1
                while candidate >= bottom {
                    let found = nodes[delimiters[candidate]].delimiter!
                    if found.marker == closer.marker, found.canOpen, found.count > 0 {
                        // "a*b**c": a run that can do both only pairs up when the lengths fit.
                        let clashes = (found.canClose || closer.canOpen) && (found.count + closer.count) % 3 == 0
                            && !(found.count % 3 == 0 && closer.count % 3 == 0)
                        if !clashes {
                            opener = candidate
                            break
                        }
                    }
                    candidate -= 1
                }
                guard let opener else {
                    bottoms[closer.marker, default: Array(repeating: 0, count: 6)][kind] = position
                    position += 1
                    continue
                }
                let openerIndex = delimiters[opener]
                let strength = closer.marker == "~" ? 2 : min(2, nodes[openerIndex].delimiter!.count, closer.count)
                let trait: Traits = closer.marker == "~" ? .strikethrough : (strength == 2 ? .strong : .emphasis)
                for index in openerIndex...closerIndex { nodes[index].run.traits.insert(trait) }
                nodes[openerIndex].run.traits.remove(trait)
                nodes[closerIndex].run.traits.remove(trait)
                nodes[openerIndex].delimiter!.count -= strength
                nodes[closerIndex].delimiter!.count -= strength
                // Delimiters between the two are text now.
                for between in delimiters[(opener + 1)..<position] { nodes[between].delimiter!.isSpent = true }
                delimiters.removeSubrange((opener + 1)..<position)
                position = opener + 1
                if nodes[openerIndex].delimiter!.count == 0 {
                    delimiters.remove(at: opener)
                    position = opener
                }
                if position < delimiters.count, nodes[delimiters[position]].delimiter!.count == 0 {
                    delimiters.remove(at: position)
                }
                for key in bottoms.keys { bottoms[key] = bottoms[key]!.map { min($0, position) } }
            }
            if isUnfinished { openToTheEnd(delimiters) }
        }

        /// Styles that were opened and not closed yet run to the end of the text.
        private mutating func openToTheEnd(_ delimiters: [Int]) {
            for index in delimiters {
                guard let delimiter = nodes[index].delimiter, !delimiter.isSpent, delimiter.canOpen, delimiter.count > 0 else { continue }
                let trait: Traits = switch (delimiter.marker, delimiter.count) {
                case ("~", _): .strikethrough
                case (_, 1): .emphasis
                case (_, 2): .strong
                default: [.strong, .emphasis]
                }
                nodes[index].delimiter!.count = 0
                for later in nodes.indices[(index + 1)...] { nodes[later].run.traits.formUnion(trait) }
            }
        }

        /// The nodes as runs, neighbours of one style joined.
        private func merged() -> [Run] {
            var runs: [Run] = []
            for node in nodes {
                var run = node.run
                if let delimiter = node.delimiter {
                    run.text = String(repeating: delimiter.marker, count: delimiter.count)
                }
                guard !run.text.isEmpty else { continue }
                if let last = runs.last, last.traits == run.traits, last.link == run.link, !last.isMath, !run.isMath,
                   !run.traits.contains(.code) {
                    runs[runs.count - 1].text += run.text
                } else {
                    runs.append(run)
                }
            }
            return runs
        }
    }
}
