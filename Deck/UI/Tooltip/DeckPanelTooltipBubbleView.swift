// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct DeckPanelTooltipBubbleView: View {
    private let tooltipHorizontalPadding: CGFloat = Const.space8
    private let tooltipVerticalPadding: CGFloat = 6
    private let maxTooltipWidth: CGFloat = 280
    private let cornerRadius: CGFloat = 8
    @Environment(\.colorScheme) private var colorScheme

    let text: String
    var alignment: TextAlignment = .center
    var maxLines: Int = 4

    var body: some View {
        tooltipContent
            .background {
                bubbleShape
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.98))
            }
            .overlay {
                bubbleShape
                    .strokeBorder(tooltipBorderColor, lineWidth: tooltipBorderWidth)
            }
            .clipShape(bubbleShape)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var tooltipContent: some View {
        if shouldWrapTooltipText {
            let contentWidth = min(maxTooltipWidth, max(1, measuredMaxLineWidth)) - tooltipHorizontalPadding * 2
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(maxLines)
                .multilineTextAlignment(alignment)
                .frame(width: contentWidth, alignment: alignment == .leading ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, tooltipHorizontalPadding)
                .padding(.vertical, tooltipVerticalPadding)
        } else {
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .multilineTextAlignment(alignment)
                .padding(.horizontal, tooltipHorizontalPadding)
                .padding(.vertical, tooltipVerticalPadding)
                .fixedSize()
        }
    }

    private var bubbleShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private var tooltipBorderColor: Color {
        colorScheme == .light
            ? Const.adaptiveGray(0.22, darkOpacity: 0.38)
            : Color(nsColor: .separatorColor).opacity(0.38)
    }

    private var tooltipBorderWidth: CGFloat {
        colorScheme == .light ? 0.8 : 0.6
    }

    private var shouldWrapTooltipText: Bool {
        text.contains("\n") || measuredMaxLineWidth > maxTooltipWidth
    }

    private var measuredMaxLineWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let widest = text
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { ceil((String($0) as NSString).size(withAttributes: [.font: font]).width) }
            .max() ?? 0
        return widest + tooltipHorizontalPadding * 2
    }
}
