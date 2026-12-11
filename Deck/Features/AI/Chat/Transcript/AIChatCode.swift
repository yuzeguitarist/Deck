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
    private static let checkpointInterval = 256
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
    private var renderedText = ""
    private var renderedLanguage = ""
    private var utf16Units: [UInt16] = []
    private var checkpoints: [SmartTextService.SyntaxCheckpoint] = [
        SmartTextService.SyntaxCheckpoint(offset: 0, state: .init())
    ]
    private var cachedMaxWidth: CGFloat = 0
    private var measuredGlyphCount: Int = 0
    private var cachedFitVersion: UInt64 = .max
    private var cachedFitSize: CGSize = .zero

    fileprivate func show(_ text: String, language: String) {
        guard let textStorage else { return }

        let isPureAppend = !renderedText.isEmpty && language == renderedLanguage && text.hasPrefix(renderedText)
        let oldUTF16Length = utf16Units.count

        if isPureAppend {
            let suffix = String(text[renderedText.endIndex...])
            guard !suffix.isEmpty else { return }
            let previousVersion = cachedFitVersion
            let previousSize = cachedFitSize
            renderedText = text
            utf16Units.append(contentsOf: suffix.utf16)

            performTextStorageMutation {
                textStorage.beginEditing()
                textStorage.append(NSAttributedString(string: suffix, attributes: Self.attributes))
                textStorage.endEditing()
            }
            textMutationVersion &+= 1
            applyIncrementalSyntaxColors(language: language, previousLength: oldUTF16Length)
            markTilesDirty(fromCharacterIndex: max(0, oldUTF16Length - 1))

            if previousVersion != .max {
                let nextSize = size(in: frame.width)
                if nextSize != previousSize {
                    invalidateIntrinsicContentSize()
                }
            } else {
                invalidateIntrinsicContentSize()
            }
        } else {
            renderedText = text
            renderedLanguage = language
            utf16Units = Array(text.utf16)
            checkpoints = [SmartTextService.SyntaxCheckpoint(offset: 0, state: .init())]
            cachedMaxWidth = 0
            measuredGlyphCount = 0

            replaceText(from: 0, with: NSAttributedString(string: text, attributes: Self.attributes))
            applyIncrementalSyntaxColors(language: language, previousLength: 0)
            markAllTilesDirty()
        }
    }

    private func applyIncrementalSyntaxColors(language: String, previousLength: Int) {
        guard let resolvedLanguage = MarkdownPreviewRenderer.fencedCodeLanguage(from: language),
              let layoutManager,
              let length = textStorage?.length,
              length > 0 else { return }

        let resumeIndex: Int
        if previousLength == 0 || checkpoints.count <= 1 {
            resumeIndex = 0
        } else {
            // Resume from the last newline-aligned checkpoint strictly before previousLength so
            // boundary tokens (e.g. `/*` across an append) scan identically to a full pass.
            var low = 0
            var high = checkpoints.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if checkpoints[mid].offset < previousLength {
                    low = mid
                } else {
                    high = mid - 1
                }
            }
            resumeIndex = low
        }

        let resumeCheckpoint = checkpoints[resumeIndex]
        if resumeIndex + 1 < checkpoints.count {
            checkpoints.removeSubrange((resumeIndex + 1)...)
        }

        let clearRange = NSRange(location: resumeCheckpoint.offset, length: max(0, length - resumeCheckpoint.offset))
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: clearRange)

        let service = SmartTextService.shared
        let palette = SmartTextService.SyntaxTokenKind.allCases.map { service.syntaxColor(for: $0) }
        var state = resumeCheckpoint.state
        var nextCheckpointOffset = resumeCheckpoint.offset + Self.checkpointInterval
        let units = utf16Units
        var appendedCheckpoints: [SmartTextService.SyntaxCheckpoint] = []

        service.scanSyntaxTokens(
            units: units,
            from: resumeCheckpoint.offset,
            until: units.count,
            state: &state,
            language: resolvedLanguage,
            checkpoint: { index, currentState in
                guard index >= nextCheckpointOffset, index > 0, index < units.count else { return }
                let prev = units[index - 1]
                if prev == 10 || prev == 13 {
                    appendedCheckpoints.append(SmartTextService.SyntaxCheckpoint(offset: index, state: currentState))
                    nextCheckpointOffset = index + Self.checkpointInterval
                }
            },
            emit: { token in
                guard token.range.location >= resumeCheckpoint.offset, token.range.length > 0 else { return }
                layoutManager.addTemporaryAttribute(.foregroundColor, value: palette[token.kind.rawValue], forCharacterRange: token.range)
            }
        )
        if !appendedCheckpoints.isEmpty {
            checkpoints.append(contentsOf: appendedCheckpoints)
        }
    }

    func size(in width: CGFloat) -> CGSize {
        if cachedFitVersion == textMutationVersion {
            return cachedFitSize
        }
        guard let layoutManager, let textContainer else { return .zero }
        if textContainer.size.width != 100_000 { textContainer.size = NSSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude) }
        layoutManager.ensureLayout(for: textContainer)

        let totalGlyphs = layoutManager.numberOfGlyphs
        if totalGlyphs < measuredGlyphCount {
            cachedMaxWidth = 0
            measuredGlyphCount = 0
        }
        if totalGlyphs > 0 {
            // Re-measure only the last touched line and newly appended lines instead of all lines.
            let startGlyph = max(0, min(measuredGlyphCount, totalGlyphs) - 1)
            if startGlyph < totalGlyphs {
                var maxW = cachedMaxWidth
                layoutManager.enumerateLineFragments(
                    forGlyphRange: NSRange(location: startGlyph, length: totalGlyphs - startGlyph)
                ) { _, used, _, _, _ in
                    if used.maxX > maxW { maxW = used.maxX }
                }
                cachedMaxWidth = maxW
            }
            measuredGlyphCount = totalGlyphs
        }
        let result = CGSize(width: ceil(cachedMaxWidth), height: max(Self.line, ceil(layoutManager.usedRect(for: textContainer).maxY)))
        cachedFitVersion = textMutationVersion
        cachedFitSize = result
        return result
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
