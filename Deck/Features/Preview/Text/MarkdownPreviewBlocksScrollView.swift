// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

struct MarkdownPreviewBlocksScrollView: View {
    let blocks: [MarkdownPreviewBlock]
    let textHorizontalInset: CGFloat
    let textVerticalInset: CGFloat
    let scrollContentInsets: NSEdgeInsets

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(blocks) { block in
                    Group {
                        switch block.content {
                        case .text(let attributedText):
                            MarkdownAttributedTextBlock(attributedText: attributedText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        case .separator:
                            MarkdownSeparatorBlock()
                        case .table(let table):
                            MarkdownTablePreviewView(table: table)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 4)
                        }
                    }
                    .padding(.top, block.id == 0 || block.isContinuation ? 0 : Const.space6)
                }
            }
            .padding(.leading, textHorizontalInset + scrollContentInsets.left)
            .padding(.trailing, textHorizontalInset + scrollContentInsets.right)
            .padding(.top, textVerticalInset + scrollContentInsets.top)
            .padding(.bottom, textVerticalInset + scrollContentInsets.bottom)
        }
        .background(Color.clear)
    }
}

private struct MarkdownSeparatorBlock: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.15 : 0.12))
            .frame(height: 1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
    }
}

private struct MarkdownAttributedTextBlock: View {
    let attributedText: NSAttributedString

    private var swiftAttributedText: AttributedString {
        (try? AttributedString(attributedText, including: \.appKit)) ?? AttributedString(attributedText.string)
    }

    var body: some View {
        Text(swiftAttributedText)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
