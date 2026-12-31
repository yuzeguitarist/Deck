// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Code with its language and a way to copy it over the first lines, which scroll away below them.
struct CodePreview: View {
    let text: String
    let language: SmartTextService.CodeLanguage
    let copy: (String) -> Void

    var body: some View {
        CodeTextView(text: text, language: language, ends: PreviewChromeMetrics.scrollEnds(top: PreviewChromeMetrics.infoBarHeight))
            .overlay(alignment: .top) { header }
    }

    /// Laid out as the bar at the bottom.
    private var header: some View {
        HStack(spacing: Const.space8) {
            Group {
                Image(systemName: language.icon)
                    .frame(width: PreviewChromeMetrics.iconSize)
                Text(language.rawValue)
            }
            .foregroundStyle(.purple)
            Spacer()
            PreviewCopyButton(text: text, copy: copy) { isCopied in
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: PreviewChromeMetrics.actionHeight, height: PreviewChromeMetrics.actionHeight)
            }
            .foregroundStyle(.secondary)
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.leading, PreviewChromeMetrics.iconInset)
        .padding(.trailing, PreviewChromeMetrics.actionInset)
        .frame(height: PreviewChromeMetrics.infoBarHeight)
    }
}
