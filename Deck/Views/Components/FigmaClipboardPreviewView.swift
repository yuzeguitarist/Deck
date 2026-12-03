// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct FigmaClipboardPreviewView: View {
    let item: ClipboardItem

    @State private var inspection: FigmaClipboardInspection?
    @State private var isLoading = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .center, spacing: Const.space12) {
            let logo = Image("figma-logo")
                .renderingMode(colorScheme == .dark ? .template : .original)
            logo
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .opacity(0.95)
                .foregroundStyle(colorScheme == .dark ? Color.white : Color.primary)

            if let inspection {
                Text(NSLocalizedString(inspection.summaryKey, comment: "Figma preview summary"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)

                let columns = [
                    GridItem(.flexible(minimum: 0), spacing: Const.space12, alignment: .leading),
                    GridItem(.flexible(minimum: 0), spacing: Const.space12, alignment: .leading)
                ]
                LazyVGrid(columns: columns, alignment: .leading, spacing: Const.space12) {
                    ForEach(inspection.infoRows, id: \.self) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(NSLocalizedString(row.titleKey, comment: "Figma preview label"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(row.value)
                                .font(.system(size: 11))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if isLoading {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Text(NSLocalizedString("正在解析 Figma 数据…", comment: "Figma preview loading"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: item.uniqueId) {
            await loadInspection()
        }
    }

    private func loadInspection() async {
        guard !isLoading else { return }
        isLoading = true
        let snapshot = item
        let result = await MainActor.run {
            FigmaClipboardRenderService.shared.inspectPayload(for: snapshot)
        }
        await MainActor.run {
            inspection = result
            isLoading = false
        }
    }
}
