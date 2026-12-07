// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

@Observable
final class CursorAssistantViewModel {
    var items: [ClipboardItem] = []
    var selectedIndex: Int = 0 {
        didSet {
            CursorAssistantService.shared.selectedIndex = selectedIndex
        }
    }
}

// MARK: - Cursor Assistant View

struct CursorAssistantView: View {
    @Bindable var viewModel: CursorAssistantViewModel
    let onSelect: (ClipboardItem) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(Array(viewModel.items.enumerated()), id: \.element.uniqueId) { index, item in
                        CursorAssistantItemRow(
                            item: item,
                            index: index,
                            isSelected: index == viewModel.selectedIndex,
                            onTap: {
                                viewModel.selectedIndex = index
                                onSelect(item)
                            }
                        )
                        .id(index)
                    }
                }
                .padding(.vertical, 4)
            }
            // Follow arrow-key selection when items exceed the visible rows (template library, #138)
            .onChange(of: viewModel.selectedIndex) { _, newIndex in
                proxy.scrollTo(newIndex)
            }
        }
        .frame(width: 420)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.ultraThinMaterial)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Item Row

private struct CursorAssistantItemRow: View {
    let item: ClipboardItem
    let index: Int
    let isSelected: Bool
    let onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            Text(index < 9 ? "\(index + 1)" : "")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(width: 18, height: 18)
                .background {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isSelected ? Color.primary.opacity(0.15) : Color.clear)
                }

            Image(systemName: item.itemType.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(width: 16)

            Text(previewText)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.2) : Color.black.opacity(0.15),
                                lineWidth: 1
                            )
                    )
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onTap()
        }
    }

    private var previewText: String {
        let maxLength = 80

        if let title = item.displayTitle {
            return title
        }

        switch item.itemType {
        case .image:
            if let image = NSImage(data: item.data) {
                let size = image.size
                return String.localizedStringWithFormat(
                    NSLocalizedString("图片 %d×%d", comment: "Cursor Assistant image size"),
                    Int(size.width),
                    Int(size.height)
                )
            }
            return NSLocalizedString("图片", comment: "Image")
        case .file:
            if let paths = item.filePaths {
                if paths.count == 1 {
                    return URL(fileURLWithPath: paths[0]).lastPathComponent
                } else {
                    return String.localizedStringWithFormat(
                        NSLocalizedString("%d 个文件", comment: "Cursor Assistant file count"),
                        paths.count
                    )
                }
            }
            return NSLocalizedString("文件", comment: "File")
        case .color:
            return item.searchText.prefix(maxLength).description
        case .url:
            return item.searchText.prefix(maxLength).description
        case .code:
            let text = item.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(text.prefix(maxLength)).replacingOccurrences(of: "\n", with: " ")
        default:
            let text = item.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(text.prefix(maxLength)).replacingOccurrences(of: "\n", with: " ")
        }
    }
}

#Preview {
    CursorAssistantView(
        viewModel: {
            let vm = CursorAssistantViewModel()
            vm.items = [
                ClipboardItem(
                    pasteboardType: .string,
                    data: "Hello World".data(using: .utf8)!,
                    previewData: nil,
                    timestamp: Int64(Date().timeIntervalSince1970),
                    appPath: "",
                    appName: "Safari",
                    searchText: "Hello World",
                    contentLength: 11,
                    tagId: -1
                ),
                ClipboardItem(
                    pasteboardType: .string,
                    data: "https://example.com".data(using: .utf8)!,
                    previewData: nil,
                    timestamp: Int64(Date().timeIntervalSince1970),
                    appPath: "",
                    appName: "Chrome",
                    searchText: "https://example.com",
                    contentLength: 19,
                    tagId: -1
                ),
            ]
            vm.selectedIndex = 0
            return vm
        }()
    ) { _ in }
    .frame(width: 320)
    .background(Color.black.opacity(0.5))
}
