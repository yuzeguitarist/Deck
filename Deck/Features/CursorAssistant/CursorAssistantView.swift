// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

@MainActor
@Observable
final class CursorAssistantViewModel {
    var items: [ClipboardItem] = []
    var selectedIndex = 0
    /// Where the pointer was when the list appeared. It selects nothing until it moves.
    @ObservationIgnored var pointer = NSPoint.zero
}

/// The items beside the insertion point, on the same glass and with the same measures as Deck's menus.
struct CursorAssistantView: View {
    private static let width: CGFloat = 360
    private static let rowHeight: CGFloat = 38
    private static let maximumRows = 8
    /// From the edge of the list to its icons.
    static let textInset = SettingsMenuMetrics.textInset

    static func size(for count: Int) -> CGSize {
        CGSize(width: width, height: CGFloat(min(count, maximumRows)) * rowHeight + SettingsMenuMetrics.padding * 2)
    }

    @Bindable var viewModel: CursorAssistantViewModel
    let onSelect: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(Array(viewModel.items.enumerated()), id: \.element.uniqueId) { index, item in
                        CursorAssistantRow(item: item, index: index, isSelected: index == viewModel.selectedIndex)
                            .frame(height: Self.rowHeight)
                            .id(index)
                            .onHover { isInside in
                                guard isInside, NSEvent.mouseLocation != viewModel.pointer else { return }
                                CursorAssistantService.shared.selectedIndex = index
                                viewModel.selectedIndex = index
                            }
                            .onTapGesture { onSelect(index) }
                    }
                }
                .padding(SettingsMenuMetrics.padding)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: viewModel.selectedIndex) { _, index in proxy.scrollTo(index) }
        }
        .modifier(PopupGlass(cornerRadius: SettingsMenuMetrics.cornerRadius))
    }
}

private struct CursorAssistantRow: View {
    private static let iconSize: CGFloat = 22

    let item: ClipboardItem
    let index: Int
    let isSelected: Bool
    @State private var thumbnail: CGImage?

    var body: some View {
        HStack(spacing: 10) {
            icon
                .frame(width: Self.iconSize, height: Self.iconSize)
            Text(title)
                .font(.system(size: SettingsMenuMetrics.fontSize))
                .foregroundStyle(SettingsColors.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if index < 9 {
                Text("\(index + 1)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(isSelected ? SettingsColors.textSecondary : SettingsColors.textTertiary)
            }
        }
        .padding(.horizontal, SettingsMenuMetrics.rowHorizontalPadding)
        .frame(maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: SettingsMenuMetrics.rowRadius, style: .continuous)
                .fill(isSelected ? SettingsColors.menuHighlight : .clear)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .task(id: item.uniqueId) {
            guard item.itemType == .image else { return }
            thumbnail = await item.loadHistoryImageThumbnail(maxPixelSize: Int(Self.iconSize * 4))?.image
        }
    }

    /// The picture or the colour itself, else the app it was copied from.
    @ViewBuilder
    private var icon: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        if let thumbnail {
            Image(decorative: thumbnail, scale: 2)
                .resizable()
                .scaledToFill()
                .frame(width: Self.iconSize, height: Self.iconSize)
                .clipShape(shape)
                .overlay(shape.strokeBorder(SettingsColors.divider, lineWidth: 0.5))
        } else if item.itemType == .color, let color = item.colorValue {
            shape.fill(Color(nsColor: color)).overlay(shape.strokeBorder(SettingsColors.divider, lineWidth: 0.5))
        } else if !item.appPath.isEmpty {
            Image(nsImage: IconCache.shared.icon(forFile: item.appPath, size: NSSize(width: Self.iconSize, height: Self.iconSize)))
                .resizable()
        } else {
            Image(systemName: item.itemType.icon)
                .font(.system(size: 14))
                .foregroundStyle(SettingsColors.textSecondary)
        }
    }

    private var title: String {
        if let title = item.displayTitle { return title }
        switch item.itemType {
        case .image:
            return NSLocalizedString("图片", comment: "Image")
        case .file:
            guard let paths = item.filePaths, let first = paths.first else { return NSLocalizedString("文件", comment: "File") }
            guard paths.count > 1 else { return URL(fileURLWithPath: first).lastPathComponent }
            return String.localizedStringWithFormat(NSLocalizedString("%d 个文件", comment: "Cursor Assistant file count"), paths.count)
        default:
            return item.listText.prefix(400).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }
}
