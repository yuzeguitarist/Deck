// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct TemplateLibrarySettingsView: View {
    @State private var templateService = TemplateLibraryService.shared
    @State private var libraryToDelete: TemplateLibrary?
    @State private var newLibraryName = ""
    @State private var isAddingLibrary = false

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .templateLibrary,
                subtitle: NSLocalizedString("为光标助手创建常用短语集合，输入触发词后快速调用", comment: "Create phrase collections for Cursor Assistant, invoke with trigger words")
            )

            SettingsSection(
                NSLocalizedString("模版库", comment: "Template Library"),
                footer: NSLocalizedString("在光标助手设置中，将触发词关联到模版库", comment: "Step 2 detail")
            ) {
                if templateService.libraries.isEmpty && !isAddingLibrary {
                    SettingsEmptyRow(title: NSLocalizedString("暂无模版库", comment: "No template libraries"))
                    SettingsDivider()
                }

                ForEach(templateService.libraries) { library in
                    libraryRow(library)
                }

                if isAddingLibrary {
                    HStack(spacing: 8) {
                        SettingsTextField(
                            placeholder: NSLocalizedString("库名称", comment: "Template library name placeholder"),
                            text: $newLibraryName,
                            onSubmit: createLibrary
                        )
                        Button(NSLocalizedString("取消", comment: "Cancel")) {
                            isAddingLibrary = false
                            newLibraryName = ""
                        }
                        .buttonStyle(SettingsButtonStyle())
                        Button(NSLocalizedString("添加", comment: "Add"), action: createLibrary)
                            .buttonStyle(SettingsButtonStyle(role: .primary))
                            .disabled(newLibraryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                    .padding(.vertical, 10)
                    SettingsDivider()
                }

                Button {
                    isAddingLibrary = true
                } label: {
                    SettingsAddRowLabel(title: NSLocalizedString("新建库", comment: "Create Library"))
                }
                .buttonStyle(.plain)
                .disabled(isAddingLibrary)
            }
        }
        .alert(
            NSLocalizedString("删除模版库", comment: "Delete library"),
            isPresented: Binding(get: { libraryToDelete != nil }, set: { if !$0 { libraryToDelete = nil } })
        ) {
            Button(NSLocalizedString("取消", comment: "Cancel"), role: .cancel) {}
            Button(NSLocalizedString("删除", comment: "Delete"), role: .destructive) {
                if let library = libraryToDelete {
                    templateService.deleteLibrary(library)
                }
            }
        } message: {
            Text(NSLocalizedString("删除后，库内所有内容将被清除，此操作不可撤销。", comment: "Delete library warning"))
        }
    }

    private func libraryRow(_ library: TemplateLibrary) -> some View {
        SettingsItemRow(
            icon: SettingsItemIcon(source: .tile(symbol: "text.quote", top: library.colorHex, bottom: library.colorHex)),
            title: library.name,
            subtitle: "\(templateService.getItemCount(for: library)) " + NSLocalizedString("项", comment: "items")
        ) {
            HStack(spacing: 6) {
                SettingsMoreButton {
                    [
                        .item(NSLocalizedString("编辑", comment: "Edit"), icon: .symbol("pencil")) {
                            SettingsNavigationState.shared.push(.templateLibrary(library.id))
                        },
                        .separator,
                        .destructive(NSLocalizedString("删除", comment: "Delete"), icon: .symbol("trash")) {
                            libraryToDelete = library
                        }
                    ]
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(SettingsColors.textTertiary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            SettingsNavigationState.shared.push(.templateLibrary(library.id))
        }
    }

    private func createLibrary() {
        let name = newLibraryName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let library = templateService.createLibrary(name: name, colorIndex: 1 + templateService.libraries.count % max(TemplateLibrary.colorPalette.count - 1, 1))
        newLibraryName = ""
        isAddingLibrary = false
        SettingsNavigationState.shared.push(.templateLibrary(library.id))
    }
}

// MARK: - Library page

/// One template library: its name and color, and its phrases.
struct TemplateLibraryDetailPage: View {
    let libraryID: UUID
    @State private var templateService = TemplateLibraryService.shared
    @State private var name = ""
    @State private var newPhrase = ""

    private var library: TemplateLibrary? {
        templateService.getLibrary(byId: libraryID)
    }

    var body: some View {
        SettingsPage {
            if let library {
                SettingsSubpageHeader(title: library.name)

                SettingsSection(NSLocalizedString("库名称", comment: "Template library name placeholder")) {
                    SettingsRow(title: NSLocalizedString("名称", comment: "Template library: name")) {
                        SettingsTextField(placeholder: library.name, text: $name) {
                            rename(library)
                        }
                        .frame(width: SettingsMetrics.fieldWidth)
                        .onChange(of: name) { _, _ in rename(library) }
                    }
                    SettingsStackedRow(title: NSLocalizedString("颜色", comment: "Template library: color"), showDivider: false) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 22, maximum: 22), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(1..<TemplateLibrary.colorPalette.count, id: \.self) { index in
                                Button {
                                    templateService.updateLibrary(library, colorIndex: index)
                                } label: {
                                    Circle()
                                        .fill(TemplateLibrary.colorPalette[index])
                                        .frame(width: 16, height: 16)
                                        .overlay {
                                            if library.colorIndex == index {
                                                Circle().strokeBorder(SettingsColors.textPrimary, lineWidth: 2)
                                                    .padding(-3)
                                            }
                                        }
                                        .padding(3)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                SettingsSection(NSLocalizedString("短语", comment: "Template library: phrases")) {
                    let items = templateService.getItems(for: library)
                    if items.isEmpty {
                        SettingsEmptyRow(title: NSLocalizedString("库内暂无内容", comment: "Empty library"))
                        SettingsDivider()
                    }
                    ForEach(items) { item in
                        SettingsItemRow(
                            icon: SettingsItemIcon(source: .symbol(item.itemType.icon), size: 18),
                            title: preview(of: item)
                        ) {
                            SettingsMoreButton { phraseMenu(for: item, isFirst: item == items.first, isLast: item == items.last) }
                        }
                    }
                    HStack(spacing: 8) {
                        SettingsTextField(
                            placeholder: NSLocalizedString("输入短语", comment: "Phrase placeholder"),
                            text: $newPhrase,
                            onSubmit: { addPhrase(to: library) }
                        )
                        Button(NSLocalizedString("添加短语", comment: "Add Phrase")) {
                            addPhrase(to: library)
                        }
                        .buttonStyle(SettingsButtonStyle())
                        .disabled(newPhrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                    .padding(.vertical, 10)
                }
            } else {
                SettingsSection {
                    SettingsEmptyRow(title: NSLocalizedString("暂无模版库", comment: "No template libraries"))
                }
            }
        }
        .onAppear {
            name = library?.name ?? ""
        }
    }

    private func rename(_ library: TemplateLibrary) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != library.name else { return }
        templateService.updateLibrary(library, name: trimmed)
    }

    private func phraseMenu(for item: TemplateItem, isFirst: Bool, isLast: Bool) -> [SettingsMenuEntry] {
        var entries: [SettingsMenuEntry] = []
        if item.pasteboardType == .string {
            entries.append(.item(NSLocalizedString("编辑", comment: "Edit"), icon: .symbol("pencil")) {
                TextEditorWindow.shared.show(
                    name: library?.name ?? "",
                    icon: nil,
                    text: item.searchText
                ) { text in
                    templateService.updateTextItem(item, text: text)
                    return true
                }
            })
        }
        if !isFirst {
            entries.append(.item(NSLocalizedString("上移", comment: "Move up"), icon: .symbol("arrow.up")) {
                templateService.moveItem(item, by: -1)
            })
        }
        if !isLast {
            entries.append(.item(NSLocalizedString("下移", comment: "Move down"), icon: .symbol("arrow.down")) {
                templateService.moveItem(item, by: 1)
            })
        }
        if !entries.isEmpty {
            entries.append(.separator)
        }
        entries.append(.destructive(NSLocalizedString("删除", comment: "Delete"), icon: .symbol("trash")) {
            templateService.removeItem(item)
        })
        return entries
    }

    private func addPhrase(to library: TemplateLibrary) {
        let phrase = newPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return }
        templateService.addTextItem(phrase, to: library)
        newPhrase = ""
    }

    private func preview(of item: TemplateItem) -> String {
        switch item.itemType {
        case .image:
            return NSLocalizedString("图片", comment: "Image")
        case .file:
            return item.searchText.isEmpty ? NSLocalizedString("文件", comment: "File") : item.searchText
        default:
            return String(item.searchText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        }
    }
}

private extension TemplateLibrary {
    /// The library's color as a hex tile color for list icons.
    var colorHex: String {
        let color = NSColor(color).usingColorSpace(.sRGB) ?? .systemBlue
        return String(
            format: "%02X%02X%02X",
            Int((color.redComponent * 255).rounded()),
            Int((color.greenComponent * 255).rounded()),
            Int((color.blueComponent * 255).rounded())
        )
    }
}
