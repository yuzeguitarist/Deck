// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The context menu of an item that is one of several selected ones: only what applies to all of them.
struct ClipItemSelectionMenu: View {
    let item: ClipboardItem
    var onDelete: (() -> Void)?
    @State private var vm = DeckViewModel.shared

    var body: some View {
        let items = vm.selection(around: item)
        let count = Int64(items.count)

        Button {
            vm.pasteSelection(around: item)
        } label: {
            Label(String.localizedStringWithFormat(NSLocalizedString("粘贴 %lld 项", comment: "Context menu: paste the selected items"), count),
                  systemImage: "doc.on.clipboard")
        }
        Button {
            vm.pasteSelection(around: item, asPlainText: true)
        } label: {
            Label("以纯文本粘贴", systemImage: "text.alignleft")
        }
        Button {
            vm.copySelection(around: item)
        } label: {
            Label(String.localizedStringWithFormat(NSLocalizedString("复制 %lld 项", comment: "Context menu: copy the selected items"), count),
                  systemImage: "doc.on.doc")
        }

        Divider()

        Button {
            items.compactMap(\.id).forEach { DeckDataStore.shared.updateItemTag(itemId: $0, tagId: DeckTag.importantTagId) }
        } label: {
            Label(ClipItemContextMenuText.markImportant, systemImage: "pin.fill")
        }
        let userTags = vm.tags.filter { !$0.isSystem }
        if !userTags.isEmpty {
            Menu {
                ForEach(userTags) { tag in
                    Button {
                        items.compactMap(\.id).forEach { DeckDataStore.shared.updateItemTag(itemId: $0, tagId: tag.id) }
                    } label: {
                        Text(tag.name)
                    }
                }
            } label: {
                Label("添加到分组", systemImage: "folder.badge.plus")
            }
        }

        Divider()

        Button(role: .destructive) {
            onDelete?()
        } label: {
            Label(String.localizedStringWithFormat(NSLocalizedString("删除 %lld 项…", comment: "Context menu: delete the selected items, after a question"), count),
                  systemImage: "trash")
        }
    }
}
