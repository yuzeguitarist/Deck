// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

/// Match mode
enum TriggerMatchMode {
    case types
    case templateLibrary
}

struct AddTriggerSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var word = ""
    @State private var matchMode: TriggerMatchMode = .types
    @State private var selectedTypes: Set<ClipItemType> = [.text]
    @State private var selectedLibraryId: UUID?

    let onAdd: (String, [ClipItemType]) -> Void
    let onBindTemplate: (String, TemplateLibrary) -> Void

    private let availableTypes: [ClipItemType] = [.text, .url, .code, .image, .file, .color]
    private var templateLibraries: [TemplateLibrary] {
        TemplateLibraryService.shared.libraries
    }

    private var canAdd: Bool {
        guard !word.isEmpty else { return false }
        switch matchMode {
        case .types:
            return !selectedTypes.isEmpty
        case .templateLibrary:
            return selectedLibraryId != nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                Image(systemName: "text.cursor")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(SettingsColors.accent)
                    .padding(.bottom, 4)
                Text(NSLocalizedString("添加触发词", comment: "Add trigger word"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                Text(NSLocalizedString("输入触发词后快速敲击触发键即可调用", comment: "Type trigger word then tap trigger key to invoke"))
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)
            }
            .padding(.top, 24)
            .padding(.bottom, 20)

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(NSLocalizedString("触发词", comment: "Trigger word"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(SettingsColors.textSecondary)
                    HStack(spacing: 8) {
                        Image(systemName: "character.cursor.ibeam")
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsColors.textTertiary)
                        TextField(NSLocalizedString("输入触发词…", comment: "Enter trigger word placeholder"), text: $word)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(SettingsColors.surfaceVariant)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(SettingsColors.divider, lineWidth: 0.5)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(NSLocalizedString("匹配类型", comment: "Match type"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(SettingsColors.textSecondary)

                    HStack(spacing: 0) {
                        ForEach([TriggerMatchMode.types, .templateLibrary], id: \.self) { mode in
                            Button {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    matchMode = mode
                                }
                            } label: {
                                Text(mode == .types
                                     ? NSLocalizedString("内容类型", comment: "Content types")
                                     : NSLocalizedString("模版库", comment: "Template Library"))
                                    .font(.system(size: 12, weight: matchMode == mode ? .semibold : .regular))
                                    .foregroundStyle(matchMode == mode ? SettingsColors.accent : SettingsColors.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .background {
                                        if matchMode == mode {
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(SettingsColors.accent.opacity(0.1))
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(SettingsColors.surfaceVariant)
                    }
                }

                if matchMode == .types {
                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8)
                    ], spacing: 8) {
                        ForEach(availableTypes, id: \.self) { type in
                            let isSelected = selectedTypes.contains(type)
                            Button {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    if isSelected {
                                        selectedTypes.remove(type)
                                    } else {
                                        selectedTypes.insert(type)
                                    }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: type.icon)
                                        .font(.system(size: 12))
                                        .frame(width: 16)
                                    Text(type.displayName)
                                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .foregroundStyle(isSelected ? SettingsColors.accent : SettingsColors.textSecondary)
                                .background {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isSelected ? SettingsColors.accent.opacity(0.1) : SettingsColors.surfaceVariant.opacity(0.6))
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(isSelected ? SettingsColors.accent.opacity(0.3) : SettingsColors.divider.opacity(0.5), lineWidth: 0.5)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    if templateLibraries.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "tray.2")
                                .font(.system(size: 14))
                                .foregroundStyle(SettingsColors.textTertiary)
                            Text(NSLocalizedString("暂无模版库，请先创建", comment: "No libraries"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(SettingsColors.surfaceVariant)
                        }
                    } else {
                        HStack {
                            Text(NSLocalizedString("选择模版库", comment: "Select library"))
                                .font(.system(size: SettingsMetrics.titleFontSize))
                                .foregroundStyle(SettingsColors.textSecondary)
                            Spacer()
                            SettingsMenuPicker(
                                selection: $selectedLibraryId,
                                options: [(nil as UUID?, NSLocalizedString("请选择", comment: "Please select"))]
                                    + templateLibraries.map { ($0.id as UUID?, $0.name) }
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 24)

            Spacer().frame(height: 24)

            Rectangle()
                .fill(SettingsColors.divider)
                .frame(height: 0.5)

            HStack(spacing: 0) {
                Button {
                    dismiss()
                } label: {
                    Text(NSLocalizedString("取消", comment: "Cancel"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)

                Rectangle()
                    .fill(SettingsColors.divider)
                    .frame(width: 0.5)

                Button {
                    guard !word.isEmpty else { return }

                    if matchMode == .types && !selectedTypes.isEmpty {
                        onAdd(word.lowercased(), Array(selectedTypes))
                    } else if matchMode == .templateLibrary,
                              let libraryId = selectedLibraryId,
                              let library = templateLibraries.first(where: { $0.id == libraryId }) {
                        onBindTemplate(word.lowercased(), library)
                    }
                    dismiss()
                } label: {
                    Text(NSLocalizedString("添加", comment: "Add"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(canAdd ? SettingsColors.accent : SettingsColors.accent.opacity(0.4))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(!canAdd)
            }
            .frame(height: 44)
        }
        .frame(width: 380)
    }
}
