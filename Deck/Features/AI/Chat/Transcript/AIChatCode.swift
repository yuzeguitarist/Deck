// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// A block of code in an answer. Like prose it hands text that is added straight to its view.
final class AIChatCode {
    let language: String
    private(set) var text: String
    private weak var view: AIChatCodeTextView?

    init(language: String, text: String) {
        self.language = language
        self.text = text
    }

    /// The language as people write it.
    var title: String {
        guard !language.isEmpty else { return NSLocalizedString("代码", comment: "AI chat: title of a code block without a language") }
        return MarkdownPreviewRenderer.fencedCodeLanguage(from: language)?.rawValue ?? language
    }

    func set(_ text: String) {
        guard text != self.text else { return }
        self.text = text
        view?.show(text, language: language)
    }

    fileprivate func show(in view: AIChatCodeTextView) {
        self.view = view
        view.code = self
        view.show(text, language: language)
    }
}

final class AIChatCodeTextView: AIChatTextView, AIChatWideText {
    static let line: CGFloat = 19
    private static let attributes: [NSAttributedString.Key: Any] = {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = line
        style.maximumLineHeight = line
        style.lineBreakMode = .byClipping
        style.tabStops = []
        style.defaultTabInterval = 30
        let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        return [
            .font: font, .foregroundColor: AIChatColors.ink, .paragraphStyle: style,
            .aiChatBaseline: ((line - (font.ascender - font.descender)) / 2 + font.ascender).rounded()
        ]
    }()

    fileprivate var code: AIChatCode?

    fileprivate func show(_ text: String, language: String) {
        replaceText(from: 0, with: NSAttributedString(string: text, attributes: Self.attributes))
        guard let language = MarkdownPreviewRenderer.fencedCodeLanguage(from: language), let layoutManager, let length = textStorage?.length else { return }
        // Colours are the layout manager's, so changing them lays nothing out again.
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
        SmartTextService.shared.enumerateSyntaxColors(in: text, language: language) { range, color in
            layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
        }
    }

    func size(in width: CGFloat) -> CGSize {
        guard let layoutManager, let textContainer else { return .zero }
        if textContainer.size.width != 100_000 { textContainer.size = NSSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude) }
        layoutManager.ensureLayout(for: textContainer)
        // What the layout manager calls used never gets narrower again while text is added.
        var width: CGFloat = 0
        layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) { _, used, _, _, _ in
            width = max(width, used.maxX)
        }
        return CGSize(width: ceil(width), height: max(Self.line, ceil(layoutManager.usedRect(for: textContainer).maxY)))
    }
}

private struct AIChatCodeRepresentable: NSViewRepresentable {
    let code: AIChatCode

    func makeNSView(context: Context) -> AIChatSidewaysView<AIChatCodeTextView> {
        let view = AIChatSidewaysView(AIChatCodeTextView(layoutManager: AIChatProseLayoutManager()), margin: CGSize(width: AIChatCodeView.inset, height: 13))
        code.show(in: view.textView)
        return view
    }

    func updateNSView(_ view: AIChatSidewaysView<AIChatCodeTextView>, context: Context) {
        if view.textView.code !== code { code.show(in: view.textView) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AIChatSidewaysView<AIChatCodeTextView>, context: Context) -> CGSize? {
        let content = nsView.size(in: proposal.width ?? 0)
        return CGSize(width: proposal.width ?? content.width, height: content.height)
    }
}

struct AIChatCodeView: View {
    let code: AIChatCode

    fileprivate static let inset: CGFloat = 14
    /// The button has the same distance from both edges and shares its centre with the corner.
    private static let button: CGFloat = 28
    private static let buttonInset = AIChatMetrics.blockRadius - button / 2

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(code.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(AIChatColors.secondary)
                Spacer(minLength: 0)
                AIChatCopyButton(tip: AIChatTip(NSLocalizedString("复制代码", comment: "AI chat: copy a block of code"))) { [code] in code.text }
            }
            .padding(.leading, Self.inset)
            .padding(.trailing, Self.buttonInset)
            .frame(height: Self.button + Self.buttonInset * 2)
            AIChatCodeRepresentable(code: code)
        }
        .background(AIChatColors.block, in: RoundedRectangle(cornerRadius: AIChatMetrics.blockRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(code.title)
    }
}
