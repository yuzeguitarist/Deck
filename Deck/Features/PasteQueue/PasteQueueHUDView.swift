// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

@Observable
final class PasteQueueHUDViewModel {
    var nextItem: ClipboardItem?
    var remainingCount: Int = 0
    var totalCount: Int = 0
}

// MARK: - HUD View

struct PasteQueueHUDView: View {
    @Bindable var viewModel: PasteQueueHUDViewModel

    var body: some View {
        HStack(spacing: Const.space12) {
            Image(systemName: "list.bullet.clipboard")
                .font(.system(size: 16, weight: .medium))

            VStack(alignment: .leading, spacing: 2) {
                if let item = viewModel.nextItem {
                    Text(itemPreviewText(item))
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                } else {
                    Text(NSLocalizedString("队列已空", comment: "Queue empty"))
                        .font(.system(size: 12, weight: .medium))
                        .opacity(0.7)
                }

                Text(
                    String.localizedStringWithFormat(
                        NSLocalizedString("剩余 %lld / %lld", comment: "Remaining queue items"),
                        Int64(viewModel.remainingCount),
                        Int64(viewModel.totalCount)
                    )
                )
                    .font(.system(size: 10))
                    .opacity(0.7)
            }

            Spacer(minLength: 0)

            Text("⇧⌘V")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .opacity(0.6)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.gray.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(.horizontal, Const.space16)
        .padding(.vertical, Const.space12)
        .background { HUDVisualEffectBackground() }
        .clipShape(Capsule())
        .frame(maxWidth: 280)
    }

    private func itemPreviewText(_ item: ClipboardItem) -> String {
        switch item.itemType {
        case .image:
            return "[IMG] \(NSLocalizedString("图片", comment: "Image"))"
        case .file:
            if let paths = item.filePaths, let first = paths.first {
                let name = URL(fileURLWithPath: first).lastPathComponent
                return "[FILE] \(name)"
            }
            return "[FILE] \(NSLocalizedString("文件", comment: "File"))"
        case .color:
            return "[COLOR] \(item.searchText.prefix(20))"
        case .url:
            return "[URL] \(item.searchText.prefix(30))"
        default:
            let text = item.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = String(text.prefix(35))
            return preview.count < text.count ? "\(preview)..." : preview
        }
    }
}

private struct HUDVisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 22
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
