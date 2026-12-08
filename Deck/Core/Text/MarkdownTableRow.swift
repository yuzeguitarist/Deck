// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated enum MarkdownTableAlignment: Sendable {
    case leading
    case center
    case trailing
}

/// A line of a Markdown table.
nonisolated enum MarkdownTableRow {
    /// The cells between the bars. Bars in code and after a backslash belong to a cell.
    static func cells(in line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }

        var cells: [String] = []
        var current = ""
        var index = trimmed.startIndex
        var activeBacktickRunLength: Int?

        while index < trimmed.endIndex {
            let character = trimmed[index]

            if character == "\\" {
                let nextIndex = trimmed.index(after: index)
                if nextIndex < trimmed.endIndex, trimmed[nextIndex] == "|" {
                    current.append("|")
                    index = trimmed.index(after: nextIndex)
                    continue
                }
                current.append(character)
                index = nextIndex
                continue
            }

            if character == "`" {
                let runStart = index
                var runEnd = index
                while runEnd < trimmed.endIndex, trimmed[runEnd] == "`" {
                    runEnd = trimmed.index(after: runEnd)
                }

                let runLength = trimmed.distance(from: runStart, to: runEnd)
                if let delimiter = activeBacktickRunLength {
                    if delimiter == runLength {
                        activeBacktickRunLength = nil
                    }
                } else {
                    activeBacktickRunLength = runLength
                }

                current.append(String(trimmed[runStart..<runEnd]))
                index = runEnd
                continue
            }

            if character == "|", activeBacktickRunLength == nil {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                index = trimmed.index(after: index)
                continue
            }

            current.append(character)
            index = trimmed.index(after: index)
        }

        cells.append(current.trimmingCharacters(in: .whitespaces))

        if trimmed.hasPrefix("|"), cells.first == "" {
            cells.removeFirst()
        }
        if trimmed.hasSuffix("|"), cells.last == "" {
            cells.removeLast()
        }

        return cells
    }

    /// How the columns are aligned, when the line is the one under a table's header.
    static func alignments(in line: String) -> [MarkdownTableAlignment]? {
        let cells = cells(in: line)
        guard cells.count >= 2 else { return nil }

        var alignments: [MarkdownTableAlignment] = []
        alignments.reserveCapacity(cells.count)

        for cell in cells {
            var marker = String(cell.filter { !$0.isWhitespace })

            let leadingColon = marker.first == ":"
            if leadingColon {
                marker.removeFirst()
            }

            let trailingColon = marker.last == ":"
            if trailingColon {
                marker.removeLast()
            }

            guard !marker.isEmpty,
                  marker.allSatisfy({ $0 == "-" }) else {
                return nil
            }

            if leadingColon && trailingColon {
                alignments.append(.center)
            } else if trailingColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }

        return alignments
    }

    /// As many cells as the table has columns: missing ones are empty, those too many join the last.
    static func fitted(_ cells: [String], to targetCount: Int) -> [String] {
        guard targetCount > 0 else { return [] }
        if cells.count == targetCount { return cells }
        if cells.count < targetCount {
            return cells + Array(repeating: "", count: targetCount - cells.count)
        }
        guard targetCount > 1 else { return [cells.joined(separator: " | ")] }
        return Array(cells.prefix(targetCount - 1)) + [cells.dropFirst(targetCount - 1).joined(separator: " | ")]
    }
}
