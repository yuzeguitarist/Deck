// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Preview Popover

struct PreviewPopoverView: View {
    let item: ClipboardItem
    @State private var calculationResult: SmartTextService.CalculationResult?
    @AppStorage(PrefKey.instantCalculation.rawValue) private var instantCalculationEnabled = DeckUserDefaults.instantCalculation

    private var calcTaskID: SmartAnalysisTaskKey {
        item.smartAnalysisTaskKey(instantCalculationEnabled: instantCalculationEnabled)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Const.space12) {
                switch item.itemType {
                case .image:
                    AsyncPreviewImageView(item: item)
                case .color:
                    if let color = item.colorValue {
                        VStack(spacing: Const.space16) {
                            RoundedRectangle(cornerRadius: Const.radius)
                                .fill(Color(nsColor: color))
                                .frame(width: 150, height: 150)

                            Text(item.searchText)
                                .font(.system(size: 18, weight: .medium, design: .monospaced))
                        }
                        .padding()
                    }
                default:
                    VStack(alignment: .leading, spacing: Const.space8) {
                        Text(item.searchText)
                            .font(.system(size: 13))
                            .textSelection(.enabled)
                            .frame(maxWidth: 500, alignment: .leading)

                        if let calcResult = calculationResult {
                            HStack(spacing: 4) {
                                Text("=")
                                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.cyan)
                                Text(calcResult.formattedResult)
                                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.cyan)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.cyan.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
            .padding()
        }
        .frame(minWidth: 300, maxWidth: 600, minHeight: 200, maxHeight: 500)
        .task(id: calcTaskID) {
            await loadCalculationIfNeeded()
        }
        .onChange(of: item.uniqueId) { _, _ in
            calculationResult = nil
        }
    }

    private func loadCalculationIfNeeded() async {
        guard item.itemType == .text || item.itemType == .code else {
            calculationResult = nil
            return
        }
        let cached = await SmartContentCache.shared.analysis(for: item)
        if Task.isCancelled { return }
        calculationResult = cached.calculationResult
    }
}
