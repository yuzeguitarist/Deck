// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Something the model did in Deck or on the web: one quiet line that opens for what it got.
struct AIChatToolView: View {
    let call: AIToolCall
    @State private var isOpen = false
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var isMotionReduced

    var body: some View {
        let presentation = AIToolPresentation(call)
        VStack(alignment: .leading, spacing: 0) {
            Button { isOpen.toggle() } label: { line(presentation) }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                // Not disabled, which would dim what is going on.
                .allowsHitTesting(call.result != nil)
                .onHover { isHovered = $0 }
                .accessibilityLabel([presentation.title, presentation.detail, presentation.outcome].compactMap { $0 }.joined(separator: ", "))
                .accessibilityHint(call.result == nil ? "" : NSLocalizedString("显示结果", comment: "AI chat: what opening a tool line does, for VoiceOver"))
            AIChatDisclosure(isOpen: isOpen) {
                AIChatToolResultView(text: Self.text(of: call)).padding(.top, 6)
            }
        }
    }

    private func line(_ presentation: AIToolPresentation) -> some View {
        HStack(spacing: 7) {
            Image(systemName: presentation.symbol)
                .font(.system(size: 12, weight: .medium))
                .symbolEffect(.pulse, options: .repeating, isActive: presentation.state == .running && !isMotionReduced)
                .frame(width: 18)
            Text(presentation.title)
                .fixedSize()
            if let detail = presentation.detail {
                Text(detail)
                    .foregroundStyle(AIChatColors.tertiary)
                    .truncationMode(.middle)
            }
            if let outcome = presentation.outcome {
                Text(outcome)
                    .foregroundStyle(AIChatColors.tertiary)
                    .layoutPriority(presentation.state == .failed ? 0 : 1)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .animation(AIChatMotion.isReduced ? nil : .easeOut(duration: AIChatDisclosure<EmptyView>.duration), value: isOpen)
                .opacity(call.result != nil && (isHovered || isOpen) ? 1 : 0)
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .foregroundStyle(isHovered && call.result != nil ? AIChatColors.text : AIChatColors.secondary)
        .frame(height: 24)
        .contentShape(Rectangle())
    }

    /// What was asked and what came back, as an outline.
    static func text(of call: AIToolCall) -> String {
        if call.tool == AIToolService.scriptTool {
            let script = AIToolResultPreview(call).lines.map { $0.kind == .label ? "\n\($0.text)" : $0.text }.joined(separator: "\n")
            if !script.isEmpty { return script }
        }
        var parts = [outline(.object(call.parameters))]
        if let result = call.result {
            var values = result.objectValue
            // An acknowledgement may be the only thing the tool returned.
            if !parts[0].isEmpty || (values?.count ?? 0) > 1 { values?["ok"] = nil }
            parts.append(outline(values.map(AIJSONValue.object) ?? result))
        }
        let text = parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
        if text.isEmpty {
            let shown = AIToolPresentation(call)
            return shown.outcome ?? shown.title
        }
        return text.count > 20_000 ? String(text.prefix(20_000)) + "\n…" : text
    }

    private static func outline(_ value: AIJSONValue, indent: String = "") -> String {
        switch value {
        case .object(let values):
            return values.sorted { $0.key < $1.key }.map { key, value in
                isNested(value) ? "\(indent)\(key):\n\(outline(value, indent: indent + "  "))" : "\(indent)\(key): \(outline(value, indent: indent + "  "))"
            }.joined(separator: "\n")
        case .array(let values):
            return values.map { value in
                let text = outline(value, indent: indent + "  ")
                return "\(indent)- " + String(text.drop { $0 == " " })
            }.joined(separator: "\n")
        case .string(let text):
            return text.contains("\n") ? text.replacingOccurrences(of: "\n", with: "\n" + indent) : text
        case .number(let number):
            return number.formatted(.number.grouping(.never))
        case .bool(let isTrue):
            return isTrue ? "true" : "false"
        case .null:
            return "–"
        }
    }

    private static func isNested(_ value: AIJSONValue) -> Bool {
        switch value {
        case .object(let values): return !values.isEmpty
        case .array(let values): return !values.isEmpty
        default: return false
        }
    }
}

private struct AIChatToolResultView: View {
    let text: String
    @State private var prose: AIChatProse

    init(text: String) {
        self.text = text
        _prose = State(initialValue: AIChatProse([AIChatTypesetter.output(text)]))
    }

    var body: some View {
        AIChatLimitedHeight(limit: 240) {
            ScrollView(.vertical) {
                AIChatProseView(prose: prose)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(AIChatColors.block, in: RoundedRectangle(cornerRadius: AIChatMetrics.blockRadius, style: .continuous))
        .padding(.leading, 25)
        .padding(.bottom, 6)
    }
}
