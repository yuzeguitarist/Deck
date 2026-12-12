// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// A stretch of Markdown in an answer, cut into what is drawn by one view each. Text that is added
/// changes only the last of them.
@Observable
final class AIChatText {
    enum Content {
        case prose(AIChatProse)
        case code(AIChatCode)
        case table(AIChatTable)
    }

    struct Section: Identifiable {
        /// The first of its blocks.
        let id: Int
        var end: Int
        let content: Content
        let indent: CGFloat
    }

    private(set) var sections: [Section] = []
    @ObservationIgnored private(set) var source = ""
    @ObservationIgnored private var stream = MarkdownStream()
    /// Blocks that were complete the last time the sections were made.
    @ObservationIgnored private var settled = 0
    @ObservationIgnored private var isFinished = false

    init() {}

    /// A complete text.
    init(_ text: String) {
        source = text
        stream.append(text)
        isFinished = true
    }

    /// The sections, read when they are first shown: a long conversation is not typeset at once.
    func prepare() {
        if sections.isEmpty, isFinished { update() }
    }

    func append(_ text: String) {
        source += text
        stream.append(text)
        update()
    }

    func finish() {
        guard !isFinished else { return }
        isFinished = true
        update()
    }

    private func update() {
        let settledBlocks = stream.blocks
        let tailBlocks = stream.tail(isUnfinished: !isFinished)
        let totalBlocks = settledBlocks.count + tailBlocks.count

        // Fast path: only the last existing section mutated in place with identical block bounds.
        if let lastIndex = sections.indices.last,
           settled == settledBlocks.count,
           sections[lastIndex].id <= settled,
           sections[lastIndex].end == totalBlocks,
           sections[lastIndex].id < totalBlocks {
            let old = sections[lastIndex]
            let updatedLast = section(
                from: old.id,
                settledBlocks: settledBlocks,
                tailBlocks: tailBlocks,
                totalCount: totalBlocks,
                reusing: old
            )
            if updatedLast.end == old.end && Self.isSame(old.content, updatedLast.content) {
                return
            }
        }

        // The section that holds the first block that may have changed, or that new ones may join.
        let first = sections.firstIndex { $0.end > settled } ?? max(0, sections.count - 1)
        var start = first < sections.count ? sections[first].id : 0
        var updated = Array(sections[..<min(first, sections.count)])
        var isChanged = false
        while start < totalBlocks {
            let old = updated.count < sections.count && sections[updated.count].id == start ? sections[updated.count] : nil
            let section = section(from: start, settledBlocks: settledBlocks, tailBlocks: tailBlocks, totalCount: totalBlocks, reusing: old)
            isChanged = isChanged || old == nil || old?.end != section.end || !Self.isSame(old?.content, section.content)
            updated.append(section)
            start = section.end
        }
        settled = settledBlocks.count
        if isChanged || updated.count != sections.count { sections = updated }
    }

    private func section(
        from start: Int,
        settledBlocks: [MarkdownBlock],
        tailBlocks: [MarkdownBlock],
        totalCount: Int,
        reusing old: Section?
    ) -> Section {
        @inline(__always)
        func block(at index: Int) -> MarkdownBlock {
            index < settledBlocks.count ? settledBlocks[index] : tailBlocks[index - settledBlocks.count]
        }

        let firstBlock = block(at: start)
        let indent = CGFloat(firstBlock.listDepth) * AIChatTypesetter.listStep + CGFloat(firstBlock.quoteDepth) * AIChatTypesetter.quoteStep
        let isUnfinished = !isFinished && start == totalCount - 1
        switch firstBlock.content {
        case .code(let language, let text):
            if case .code(let code)? = old?.content, code.language == language {
                code.set(text)
                return Section(id: start, end: start + 1, content: .code(code), indent: indent)
            }
            return Section(id: start, end: start + 1, content: .code(AIChatCode(language: language, text: text)), indent: indent)
        case .table(let header, let alignments, let rows):
            if case .table(let table)? = old?.content {
                table.set(header: header, alignments: alignments, rows: rows, isUnfinished: isUnfinished)
                return Section(id: start, end: start + 1, content: .table(table), indent: indent)
            }
            let table = AIChatTable(header: header, alignments: alignments, rows: rows, isUnfinished: isUnfinished)
            return Section(id: start, end: start + 1, content: .table(table), indent: indent)
        case .paragraph, .heading, .item, .math, .rule:
            break
        }

        var end = start
        while end < totalCount, Self.isProse(block(at: end)) { end += 1 }
        func set(from index: Int) -> [NSAttributedString] {
            (index..<end).map { index in
                AIChatTypesetter.text(
                    block(at: index),
                    after: index > start ? block(at: index - 1) : nil,
                    isUnfinished: !isFinished && index == totalCount - 1
                )
            }
        }
        if case .prose(let prose)? = old?.content {
            let kept = max(0, min(settled, end) - start)
            prose.replace(after: kept, with: set(from: start + kept))
            return Section(id: start, end: end, content: .prose(prose), indent: 0)
        }
        return Section(id: start, end: end, content: .prose(AIChatProse(set(from: start))), indent: 0)
    }

    private static func isProse(_ block: MarkdownBlock) -> Bool {
        switch block.content {
        case .paragraph, .heading, .item, .math, .rule: return true
        case .code, .table: return false
        }
    }

    private static func isSame(_ old: Content?, _ new: Content) -> Bool {
        switch (old, new) {
        case (.prose(let a)?, .prose(let b)): return a === b
        case (.code(let a)?, .code(let b)): return a === b
        case (.table(let a)?, .table(let b)): return a === b
        default: return false
        }
    }
}

struct AIChatMarkdownView: View {
    let text: AIChatText

    var body: some View {
        Group {
            if text.sections.count > 16 {
                LazyVStack(alignment: .leading, spacing: AIChatMetrics.sectionSpacing) {
                    sectionViews
                }
            } else {
                VStack(alignment: .leading, spacing: AIChatMetrics.sectionSpacing) {
                    sectionViews
                }
            }
        }
        .onAppear { text.prepare() }
    }

    @ViewBuilder
    private var sectionViews: some View {
        ForEach(text.sections) { section in
            Group {
                switch section.content {
                case .prose(let prose): AIChatProseView(prose: prose)
                case .code(let code): AIChatCodeView(code: code)
                case .table(let table): AIChatTableView(table: table)
                }
            }
            .padding(.leading, section.indent)
        }
    }
}
