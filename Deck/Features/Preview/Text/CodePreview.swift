// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Code with its language and a way to copy it over the first lines, which scroll away below them.
struct CodePreview: View {
    let text: String
    let language: SmartTextService.CodeLanguage
    /// The height of what lies over the lower end.
    let bottomInset: CGFloat
    let copy: (String) -> Void

    private static let headerHeight: CGFloat = 42

    var body: some View {
        CodeTextView(text: text, language: language, topInset: Self.headerHeight, bottomInset: bottomInset)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.18))
            .overlay(alignment: .top) {
                ZStack {
                    ProgressiveBlur(edge: .top)
                    HStack {
                        Label(language.rawValue, systemImage: language.icon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.purple)
                        Spacer()
                        PreviewCopyButton(text: text, copy: copy) { isCopied in
                            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10))
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 24)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, Const.space12)
                }
                .frame(height: Self.headerHeight)
            }
    }
}
