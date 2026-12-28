// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

extension RecognizedValue {
    var symbol: String {
        switch kind {
        case .result: "equal"
        case .email: "envelope"
        case .phone: "phone"
        case .link: "link"
        case .ipAddress: "network"
        }
    }

    var kindName: String {
        switch kind {
        case .result: String(localized: "计算结果")
        case .email: String(localized: "邮箱地址")
        case .phone: String(localized: "电话号码")
        case .link: String(localized: "链接")
        case .ipAddress: String(localized: "IP 地址")
        }
    }

    var openLabel: String {
        switch kind {
        case .email: String(localized: "写邮件")
        case .phone: String(localized: "拨打")
        default: String(localized: "打开")
        }
    }
}

/// What was recognized in a text, at the end of the bar. It reaches to the edge of the preview, and what has no
/// room there scrolls. A click copies.
struct RecognizedValueRow: View {
    let values: [RecognizedValue]
    let copy: (String) -> Void
    @State private var width: CGFloat = 0

    /// Where the row fades out beside the text before it.
    private static let start: CGFloat = 12

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Const.space6) {
                ForEach(values, id: \.self) { value in
                    RecognizedValueChip(value: value, copy: copy)
                }
            }
            .padding(.leading, Self.start)
            .padding(.trailing, (PreviewChromeMetrics.infoBarHeight - PreviewChromeMetrics.actionHeight) / 2)
            // As high as the bar, so the edge of the glass is not cut off.
            .frame(minWidth: width, minHeight: PreviewChromeMetrics.infoBarHeight, alignment: .trailing)
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .modifier(TagScrollEdgeFeather(edges: TagScrollEdges(left: 1, right: 0)))
    }
}

private struct RecognizedValueChip: View {
    let value: RecognizedValue
    let copy: (String) -> Void

    /// A longer one is cut in the middle, where an address says least.
    private static let maximumWidth: CGFloat = 240

    var body: some View {
        HStack(spacing: 0) {
            PreviewCopyButton(text: value.text, copy: copy) { isCopied in
                HStack(spacing: Const.space6) {
                    Image(systemName: isCopied ? "checkmark" : value.symbol)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 13)
                    Text(value.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: Self.maximumWidth)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.leading, PreviewChromeMetrics.actionHorizontalPadding)
                .padding(.trailing, value.url == nil ? PreviewChromeMetrics.actionHorizontalPadding : Const.space4)
            }
            .deckPanelTooltip(String(localized: "拷贝") + " " + value.kindName, placement: .top)
            if let url = value.url {
                PreviewGlassButton(symbol: "arrow.up.forward", label: value.openLabel, height: PreviewChromeMetrics.actionHeight, isEnabled: true) {
                    NSWorkspace.shared.open(url)
                }
                .deckPanelTooltip(value.openLabel, placement: .top)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .frame(height: PreviewChromeMetrics.actionHeight)
        .modifier(PreviewGlassCapsule())
    }
}
