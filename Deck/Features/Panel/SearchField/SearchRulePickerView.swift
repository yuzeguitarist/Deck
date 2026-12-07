// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Search rule picker popup triggered by /

import SwiftUI

struct SearchRulePickerView: View {
    @State private var vm = DeckViewModel.shared
    @State private var hoveredRuleIndex: Int?
    let width: CGFloat

    var body: some View {
        sizedContent
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(.white.opacity(0.08), lineWidth: 1)
            )
    }

    @ViewBuilder
    private var sizedContent: some View {
        if vm.layoutMode == .vertical {
            // Portrait keeps the original width/margin relationship so the popup feel when docked left/right is unchanged.
            pickerContent
                .frame(width: width)
                .padding(.horizontal, 8)
                .padding(.top, vm.rulePickerMode == .list ? 8 : 7)
                .padding(.bottom, 8)
        } else {
            pickerContent
                .padding(.horizontal, 8)
                .padding(.top, vm.rulePickerMode == .list ? 8 : 7)
                .padding(.bottom, 8)
                .frame(width: width)
        }
    }

    @ViewBuilder
    private var pickerContent: some View {
        Group {
            if vm.rulePickerMode == .list {
                ruleList
            } else {
                ruleHint
            }
        }
    }

    private var rules: [SearchRuleKind] { SearchRuleKind.allCases }

    private var ruleList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(rules.enumerated()), id: \.offset) { index, kind in
                let isSelected = index == vm.rulePickerSelectionIndex
                let isHovered = hoveredRuleIndex == index

                HStack(spacing: 10) {
                    Text(kind.tokenText)
                        .font(.system(size: 13, weight: .semibold))

                    Text(kind.shortDescription)
                        .font(.system(size: 12))
                        .opacity(0.85)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(rowBackground(isSelected: isSelected, isHovered: isHovered))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onHover { hovering in
                    withAnimation(.easeOut(duration: 0.10)) {
                        if hovering {
                            hoveredRuleIndex = index
                        } else if hoveredRuleIndex == index {
                            hoveredRuleIndex = nil
                        }
                    }
                }
                .onTapGesture {
                    vm.rulePickerSelectionIndex = index
                    vm.activateRule(kind)
                }
            }
        }
    }

    private var ruleHint: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let kind = vm.rulePickerHintKind {
                HStack(spacing: 8) {
                    Text(kind.tokenText)
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(nsColor: kind.pillColor).opacity(0.16))
                        .cornerRadius(8)

                    Spacer(minLength: 8)

                    Text("Esc")
                        .font(.system(size: 11))
                        .opacity(0.55)
                }

                Text(kind.helpText)
                    .font(.system(size: 12))
                    .opacity(0.95)
                    .lineLimit(nil)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(String(localized: "search_rule.close", comment: "Close hint for rule picker"))
                    .font(.system(size: 12))
                    .opacity(0.75)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func rowBackground(isSelected: Bool, isHovered: Bool) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.12))
        } else if isHovered {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        } else {
            Color.clear
        }
    }
}
