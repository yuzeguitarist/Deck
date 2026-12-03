// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct TemplateLibrarySettingsView: View {
    @State private var templateService = TemplateLibraryService.shared
    @State private var selectedLibrary: TemplateLibrary?
    @State private var showCreateLibrary = false
    @State private var showDeleteConfirm = false
    @State private var libraryToDelete: TemplateLibrary?

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsSectionHeader(
                    title: NSLocalizedString("模版库", comment: "Template Library"),
                    subtitle: NSLocalizedString("为光标助手创建常用短语集合，输入触发词后快速调用", comment: "Create phrase collections for Cursor Assistant, invoke with trigger words")
                ) {
                    SettingsIconButton(systemName: "plus", help: NSLocalizedString("新建库", comment: "Create Library")) {
                        showCreateLibrary = true
                    }
                }
                .padding(.bottom, -6)

                if templateService.libraries.isEmpty {
                    EmptyLibraryView()
                } else {
                    VStack(spacing: 12) {
                        ForEach(templateService.libraries) { library in
                            TemplateLibraryCard(
                                library: library,
                                isExpanded: selectedLibrary?.id == library.id,
                                onToggle: {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        if selectedLibrary?.id == library.id {
                                            selectedLibrary = nil
                                        } else {
                                            selectedLibrary = library
                                        }
                                    }
                                },
                                onDelete: {
                                    libraryToDelete = library
                                    showDeleteConfirm = true
                                }
                            )
                        }
                    }
                }

                UsageTipsCard()
            }
        }
        .sheet(isPresented: $showCreateLibrary) {
            CreateTemplateLibrarySheet()
        }
        .alert(NSLocalizedString("删除模版库", comment: "Delete library"), isPresented: $showDeleteConfirm) {
            Button(NSLocalizedString("取消", comment: "Cancel"), role: .cancel) {}
            Button(NSLocalizedString("删除", comment: "Delete"), role: .destructive) {
                if let library = libraryToDelete {
                    templateService.deleteLibrary(library)
                    if selectedLibrary?.id == library.id {
                        selectedLibrary = nil
                    }
                }
            }
        } message: {
            Text(NSLocalizedString("删除后，库内所有内容将被清除，此操作不可撤销。", comment: "Delete library warning"))
        }
    }
}

private struct EmptyLibraryView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "tray.2")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(SettingsColors.textTertiary)

            VStack(spacing: 6) {
                Text(NSLocalizedString("暂无模版库", comment: "No template libraries"))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(SettingsColors.textSecondary)
                Text(NSLocalizedString("点击右上角创建第一个模版库", comment: "Click above to create your first library"))
                    .font(.system(size: 13))
                    .foregroundStyle(SettingsColors.textTertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SettingsColors.surface)
        }
    }
}

// MARK: - Usage Tips Card

private struct UsageTipsCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(SettingsColors.accent)
                Text(NSLocalizedString("如何使用模版库", comment: "How to use Template Library"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 12)

            VStack(spacing: 0) {
                UsageStepRow(
                    step: 1,
                    icon: "plus.rectangle.on.rectangle",
                    title: NSLocalizedString("创建模版库并添加短语", comment: "Create library and add phrases"),
                    detail: NSLocalizedString("点击“新建库”，然后通过“添加短语”按钮或在主面板右键剪贴板记录添加", comment: "Step 1 detail")
                )

                UsageStepRow(
                    step: 2,
                    icon: "text.cursor",
                    title: NSLocalizedString("设置触发词", comment: "Set trigger words"),
                    detail: NSLocalizedString("在光标助手设置中，将触发词关联到模版库", comment: "Step 2 detail")
                )

                UsageStepRow(
                    step: 3,
                    icon: "bolt.fill",
                    title: NSLocalizedString("快速调用", comment: "Quick invoke"),
                    detail: NSLocalizedString("在任意应用中输入触发词，快速敲击触发键三次即可弹出模版列表", comment: "Step 3 detail"),
                    isLast: true
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SettingsColors.surface)
        }
    }
}

private struct UsageStepRow: View {
    let step: Int
    let icon: String
    let title: String
    let detail: String
    var isLast: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(SettingsColors.accent.opacity(0.12))
                    .frame(width: 24, height: 24)
                Text("\(step)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(SettingsColors.accent)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsColors.accent)
                        .frame(width: 14)
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SettingsColors.textPrimary)
                }
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textTertiary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle()
                    .fill(SettingsColors.divider)
                    .frame(height: 0.5)
                    .padding(.leading, 52)
                    .padding(.trailing, 16)
            }
        }
    }
}

// MARK: - Template Library Card

private struct TemplateLibraryCard: View {
    let library: TemplateLibrary
    let isExpanded: Bool
    let onToggle: () -> Void
    let onDelete: () -> Void

    @State private var templateService = TemplateLibraryService.shared
    @State private var isEditing = false
    @State private var editName = ""
    @State private var editColorIndex = 0
    @State private var isHeaderHovering = false
    @State private var newPhrase = ""
    @State private var showAddPhrase = false

    var items: [TemplateItem] {
        templateService.getItems(for: library)
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(library.color)
                        .frame(width: 4, height: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(library.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(SettingsColors.textPrimary)

                        Text("\(items.count) " + NSLocalizedString("项", comment: "items"))
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsColors.textTertiary)
                    }

                    Spacer()

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SettingsColors.textTertiary)
                        .frame(width: 24, height: 24)
                        .background {
                            Circle()
                                .fill(SettingsColors.surfaceVariant)
                        }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background {
                if isHeaderHovering && !isExpanded {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(SettingsColors.surfaceVariant.opacity(0.5))
                }
            }
            .onHover { isHeaderHovering = $0 }

            if isExpanded {
                Rectangle()
                    .fill(SettingsColors.divider)
                    .frame(height: 1)
                    .padding(.horizontal, 14)

                VStack(spacing: 0) {
                    if items.isEmpty {
                        HStack {
                            Image(systemName: "tray")
                                .font(.system(size: 14))
                                .foregroundStyle(SettingsColors.textTertiary)
                            Text(NSLocalizedString("库内暂无内容", comment: "Empty library"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textTertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else {
                        ForEach(items) { item in
                            TemplateItemRow(item: item) {
                                templateService.removeItem(item)
                            }
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        newPhrase = ""
                        showAddPhrase = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .medium))
                            Text(NSLocalizedString("添加短语", comment: "Add Phrase"))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(SettingsColors.accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(SettingsColors.accent.opacity(0.1))
                        }
                    }
                    .buttonStyle(.plain)

                    Button {
                        editName = library.name
                        editColorIndex = library.colorIndex
                        isEditing = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "pencil")
                                .font(.system(size: 11, weight: .medium))
                            Text(NSLocalizedString("编辑", comment: "Edit"))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(SettingsColors.accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(SettingsColors.accent.opacity(0.1))
                        }
                    }
                    .buttonStyle(.plain)

                    Button(action: onDelete) {
                        HStack(spacing: 6) {
                            Image(systemName: "trash")
                                .font(.system(size: 11, weight: .medium))
                            Text(NSLocalizedString("删除", comment: "Delete"))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(.red)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.red.opacity(0.1))
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 14)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SettingsColors.surface)
        }
        .sheet(isPresented: $isEditing) {
            EditTemplateLibrarySheet(library: library, name: $editName, colorIndex: $editColorIndex)
        }
        .sheet(isPresented: $showAddPhrase) {
            AddTemplatePhraseSheet(library: library, phrase: $newPhrase)
        }
    }
}

// MARK: - Template Item Row

private struct TemplateItemRow: View {
    let item: TemplateItem
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.itemType.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(iconColor)
                }

            Text(previewText)
                .font(.system(size: 13))
                .foregroundStyle(SettingsColors.textPrimary)
                .lineLimit(1)

            Spacer()

            if isHovering {
                Button(action: onDelete) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(SettingsColors.textTertiary)
                        .frame(width: 22, height: 22)
                        .background {
                            Circle()
                                .fill(SettingsColors.surfaceVariant)
                        }
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background {
            if isHovering {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(SettingsColors.surfaceVariant.opacity(0.5))
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
    }

    private var iconColor: Color {
        switch item.itemType {
        case .text, .richText: return .blue
        case .image: return .green
        case .file: return .purple
        case .url: return .orange
        case .color: return .pink
        case .code: return .cyan
        }
    }

    private var previewText: String {
        switch item.itemType {
        case .image:
            return NSLocalizedString("图片", comment: "Image")
        case .file:
            return item.searchText.isEmpty ? NSLocalizedString("文件", comment: "File") : item.searchText
        default:
            let text = item.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(text.prefix(60))
        }
    }
}

// MARK: - Create Library Sheet

private struct CreateTemplateLibrarySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var colorIndex = 1

    private let colorColumns = Array(repeating: GridItem(.fixed(32), spacing: 10), count: 8)

    var body: some View {
        VStack(spacing: 20) {
            Text(NSLocalizedString("新建模版库", comment: "Create Template Library"))
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .center)

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(NSLocalizedString("库名称", comment: "Library name"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("", text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(NSLocalizedString("颜色", comment: "Color"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: colorColumns, spacing: 10) {
                        ForEach(1..<TemplateLibrary.colorPalette.count, id: \.self) { index in
                            ColorPickerCircle(
                                color: TemplateLibrary.colorPalette[index],
                                isSelected: colorIndex == index
                            ) {
                                colorIndex = index
                            }
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Text(NSLocalizedString("取消", comment: "Cancel"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(SettingsColors.surfaceVariant)
                        }
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)

                Button {
                    guard !name.isEmpty else { return }
                    _ = TemplateLibraryService.shared.createLibrary(name: name, colorIndex: colorIndex)
                    dismiss()
                } label: {
                    Text(NSLocalizedString("创建", comment: "Create"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(light: "FFFFFF", dark: "1C1C1E"))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(name.isEmpty ? SettingsColors.accentButton.opacity(0.35) : SettingsColors.accentButton)
                        }
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 380)
    }
}

// MARK: - Edit Library Sheet

private struct EditTemplateLibrarySheet: View {
    @Environment(\.dismiss) private var dismiss
    let library: TemplateLibrary
    @Binding var name: String
    @Binding var colorIndex: Int

    private let colorColumns = Array(repeating: GridItem(.fixed(32), spacing: 10), count: 8)

    var body: some View {
        VStack(spacing: 20) {
            Text(NSLocalizedString("编辑模版库", comment: "Edit Library"))
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .center)

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(NSLocalizedString("库名称", comment: "Library name"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("", text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(NSLocalizedString("颜色", comment: "Color"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: colorColumns, spacing: 10) {
                        ForEach(1..<TemplateLibrary.colorPalette.count, id: \.self) { index in
                            ColorPickerCircle(
                                color: TemplateLibrary.colorPalette[index],
                                isSelected: colorIndex == index
                            ) {
                                colorIndex = index
                            }
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Text(NSLocalizedString("取消", comment: "Cancel"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(SettingsColors.surfaceVariant)
                        }
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)

                Button {
                    guard !name.isEmpty else { return }
                    TemplateLibraryService.shared.updateLibrary(library, name: name, colorIndex: colorIndex)
                    dismiss()
                } label: {
                    Text(NSLocalizedString("保存", comment: "Save"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(light: "FFFFFF", dark: "1C1C1E"))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(name.isEmpty ? SettingsColors.accentButton.opacity(0.35) : SettingsColors.accentButton)
                        }
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 380)
    }
}

// MARK: - Add Phrase Sheet

private struct AddTemplatePhraseSheet: View {
    @Environment(\.dismiss) private var dismiss
    let library: TemplateLibrary
    @Binding var phrase: String

    private var canAdd: Bool {
        !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 20) {
            Text(NSLocalizedString("添加短语", comment: "Add Phrase"))
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .center)

            VStack(alignment: .leading, spacing: 10) {
                Text(NSLocalizedString("模版库", comment: "Template Library"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Circle()
                        .fill(library.color)
                        .frame(width: 8, height: 8)
                    Text(library.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SettingsColors.textPrimary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(NSLocalizedString("短语内容", comment: "Phrase content"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField(NSLocalizedString("输入短语", comment: "Phrase placeholder"), text: $phrase)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Text(NSLocalizedString("取消", comment: "Cancel"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(SettingsColors.surfaceVariant)
                        }
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)

                Button {
                    guard canAdd else { return }
                    TemplateLibraryService.shared.addTextItem(phrase, to: library)
                    dismiss()
                } label: {
                    Text(NSLocalizedString("添加", comment: "Add"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(light: "FFFFFF", dark: "1C1C1E"))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(canAdd ? SettingsColors.accentButton : SettingsColors.accentButton.opacity(0.35))
                        }
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(!canAdd)
            }
        }
        .padding(24)
        .frame(width: 380)
        .onAppear {
            phrase = ""
        }
    }
}

// MARK: - Color Picker Circle

private struct ColorPickerCircle: View {
    let color: Color
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 26, height: 26)
                .overlay {
                    if isSelected {
                        Circle()
                            .strokeBorder(.white, lineWidth: 2.5)
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .scaleEffect(isHovering ? 1.1 : 1.0)
                .shadow(color: color.opacity(isSelected ? 0.4 : 0), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.easeInOut(duration: 0.15), value: isHovering)
    }
}
