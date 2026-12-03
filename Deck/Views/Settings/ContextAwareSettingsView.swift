// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Context-aware settings page: lets users view and edit per-app preferences

import SwiftUI

struct AppPreferenceEntry: Identifiable, Hashable {
    let id: String
    let bundleId: String
    let types: [String]
    let isUserDefined: Bool
    let isOverridden: Bool
    let originalTypes: [String]?

    init(bundleId: String, types: [String], isUserDefined: Bool = false, isOverridden: Bool = false, originalTypes: [String]? = nil) {
        self.id = bundleId
        self.bundleId = bundleId
        self.types = types
        self.isUserDefined = isUserDefined
        self.isOverridden = isOverridden
        self.originalTypes = originalTypes
    }
}

struct ContextAwareSettingsView: View {
    @State private var isEnabled = DeckUserDefaults.contextAwareEnabled
    @State private var allEntries: [AppPreferenceEntry] = []
    @State private var searchText = ""
    @State private var showingAddSheet = false
    @State private var editingEntry: AppPreferenceEntry?

    private let availableTypes = ["code", "text", "image", "color", "url", "file"]

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsCard {
                    SettingsSection(NSLocalizedString("功能设置", comment: "Feature Settings")) {
                        SettingsToggleRow(
                            icon: "sparkles.rectangle.stack",
                            iconColor: .purple,
                            title: NSLocalizedString("启用上下文感知", comment: "Enable Context Aware"),
                            subtitle: NSLocalizedString("在 Xcode 中优先显示代码，在 Photoshop 中优先显示图片和颜色", comment: "Prioritize code in Xcode, images and colors in Photoshop"),
                            isOn: $isEnabled,
                            showDivider: false
                        )
                        .onChange(of: isEnabled) { _, newValue in
                            DeckUserDefaults.contextAwareEnabled = newValue
                        }
                    }
                }

                SettingsSection(NSLocalizedString("应用配置", comment: "App Preferences")) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(SettingsColors.textSecondary)
                            TextField(NSLocalizedString("搜索应用 Bundle ID...", comment: "Search app Bundle ID"), text: $searchText)
                                .textFieldStyle(.plain)
                            if !searchText.isEmpty {
                                Button {
                                    searchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(SettingsColors.textSecondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .font(.system(size: SettingsMetrics.titleFontSize))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(SettingsColors.surfaceVariant, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(10)

                        SettingsDivider()

                        if filteredEntries.isEmpty {
                            HStack {
                                Spacer()
                                VStack(spacing: 8) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 24))
                                        .foregroundStyle(SettingsColors.textTertiary)
                                    Text(NSLocalizedString("无匹配结果", comment: "No matching results"))
                                        .font(.system(size: 13))
                                        .foregroundStyle(SettingsColors.textSecondary)
                                }
                                .padding(.vertical, 24)
                                Spacer()
                            }
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { index, entry in
                                    AppPreferenceRow(
                                        entry: entry,
                                        onEdit: { editingEntry = entry },
                                        onRestore: entry.isOverridden ? { restoreDefault(entry) } : nil,
                                        onDelete: entry.isUserDefined && !entry.isOverridden ? { deleteEntry(entry) } : nil
                                    )

                                    if index < filteredEntries.count - 1 {
                                        SettingsDivider()
                                    }
                                }
                            }
                        }
                    }
                } accessory: {
                    Text(String(format: NSLocalizedString("%d 个应用", comment: "Apps count"), filteredEntries.count))
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsColors.textTertiary)
                        .padding(.trailing, 4)
                    SettingsIconButton(systemName: "plus", help: NSLocalizedString("添加新应用配置", comment: "Add new app preference")) {
                        showingAddSheet = true
                    }
                }

                SettingsSection(NSLocalizedString("类型说明", comment: "Type Explanations")) {
                    VStack(alignment: .leading, spacing: 12) {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            TypeExplanationRow(type: "code", icon: "chevron.left.forwardslash.chevron.right", description: NSLocalizedString("代码片段", comment: "Code snippet"))
                            TypeExplanationRow(type: "text", icon: "doc.text", description: NSLocalizedString("纯文本", comment: "Plain text"))
                            TypeExplanationRow(type: "image", icon: "photo", description: NSLocalizedString("图片", comment: "Image"))
                            TypeExplanationRow(type: "color", icon: "paintpalette", description: NSLocalizedString("颜色值", comment: "Color value"))
                            TypeExplanationRow(type: "url", icon: "link", description: NSLocalizedString("网址链接", comment: "URL"))
                            TypeExplanationRow(type: "file", icon: "doc", description: NSLocalizedString("文件路径", comment: "File path"))
                        }
                    }
                    .padding(16)
                }

                SettingsCard {
                    SettingsInfoContent(
                        icon: "lightbulb",
                        iconColor: .yellow,
                        title: NSLocalizedString("提示", comment: "Tips"),
                        items: [
                            NSLocalizedString("点击任意应用可编辑其偏好类型", comment: "Click any app to edit its preferred types"),
                            NSLocalizedString("用户修改会覆盖内置配置", comment: "User changes override built-in configuration"),
                            NSLocalizedString("可随时恢复为默认配置", comment: "Can restore to default configuration anytime")
                        ]
                    )
                }
            }
        }
        .onAppear {
            loadEntries()
        }
        .sheet(isPresented: $showingAddSheet) {
            AddAppPreferenceSheet(availableTypes: availableTypes) { bundleId, types in
                addEntry(bundleId: bundleId, types: types)
            }
        }
        .sheet(item: $editingEntry) { entry in
            EditAppPreferenceSheet(
                entry: entry,
                availableTypes: availableTypes,
                isBuiltIn: !entry.isUserDefined || entry.isOverridden
            ) { bundleId, types in
                updateEntry(bundleId: bundleId, types: types)
            }
        }
    }

    private var filteredEntries: [AppPreferenceEntry] {
        if searchText.isEmpty {
            return allEntries
        }
        return allEntries.filter { $0.bundleId.localizedCaseInsensitiveContains(searchText) }
    }

    private func loadEntries() {
        let builtInPrefs = ContextAwareService.shared.getBuiltInPreferences()
        let userPrefs = DeckUserDefaults.userAppTypePreferences

        var entries: [AppPreferenceEntry] = []

        for (bundleId, types) in builtInPrefs {
            if let userTypes = userPrefs[bundleId] {
                entries.append(AppPreferenceEntry(
                    bundleId: bundleId,
                    types: userTypes,
                    isUserDefined: false,
                    isOverridden: true,
                    originalTypes: types
                ))
            } else {
                entries.append(AppPreferenceEntry(
                    bundleId: bundleId,
                    types: types,
                    isUserDefined: false,
                    isOverridden: false,
                    originalTypes: nil
                ))
            }
        }

        for (bundleId, types) in userPrefs {
            if builtInPrefs[bundleId] == nil {
                entries.append(AppPreferenceEntry(
                    bundleId: bundleId,
                    types: types,
                    isUserDefined: true,
                    isOverridden: false,
                    originalTypes: nil
                ))
            }
        }

        allEntries = entries.sorted { a, b in
            if a.isUserDefined != b.isUserDefined {
                return a.isUserDefined
            }
            if a.isOverridden != b.isOverridden {
                return a.isOverridden
            }
            return a.bundleId < b.bundleId
        }
    }

    private func addEntry(bundleId: String, types: [String]) {
        var prefs = DeckUserDefaults.userAppTypePreferences
        prefs[bundleId] = types
        DeckUserDefaults.userAppTypePreferences = prefs
        ContextAwareService.shared.setUserOverride(bundleId: bundleId, types: types)
        loadEntries()
    }

    private func updateEntry(bundleId: String, types: [String]) {
        var prefs = DeckUserDefaults.userAppTypePreferences
        prefs[bundleId] = types
        DeckUserDefaults.userAppTypePreferences = prefs
        ContextAwareService.shared.setUserOverride(bundleId: bundleId, types: types)
        loadEntries()
    }

    private func deleteEntry(_ entry: AppPreferenceEntry) {
        var prefs = DeckUserDefaults.userAppTypePreferences
        prefs.removeValue(forKey: entry.bundleId)
        DeckUserDefaults.userAppTypePreferences = prefs
        ContextAwareService.shared.removeUserOverride(bundleId: entry.bundleId)
        loadEntries()
    }

    private func restoreDefault(_ entry: AppPreferenceEntry) {
        var prefs = DeckUserDefaults.userAppTypePreferences
        prefs.removeValue(forKey: entry.bundleId)
        DeckUserDefaults.userAppTypePreferences = prefs
        ContextAwareService.shared.removeUserOverride(bundleId: entry.bundleId)
        loadEntries()
    }
}

// MARK: - Subviews

struct AppPreferenceRow: View {
    let entry: AppPreferenceEntry
    let onEdit: () -> Void
    let onRestore: (() -> Void)?
    let onDelete: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(entry.bundleId)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(SettingsColors.textPrimary)
                        .lineLimit(1)

                    if entry.isUserDefined && !entry.isOverridden {
                        Text("新增")
                            .font(.system(size: 10))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.2))
                            .foregroundStyle(.green)
                            .clipShape(Capsule())
                    } else if entry.isOverridden {
                        Text("已修改")
                            .font(.system(size: 10))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.2))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())
                    }
                }

                HStack(spacing: 4) {
                    ForEach(entry.types, id: \.self) { type in
                        TypeBadge(type: type)
                    }
                }
            }

            Spacer()

            if isHovering {
                HStack(spacing: 8) {
                    Button { onEdit() } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsColors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("编辑")

                    if let onRestore {
                        Button { onRestore() } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 12))
                                .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                        .help("恢复默认")
                    }

                    if let onDelete {
                        Button { onDelete() } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 12))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                        .help("删除")
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture { onEdit() }
        .onHover { hovering in isHovering = hovering }
    }
}

struct TypeBadge: View {
    let type: String

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: iconForType(type))
                .font(.system(size: 9))
            Text(displayNameForType(type))
                .font(.system(size: 10))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(colorForType(type).opacity(0.15))
        .foregroundStyle(colorForType(type))
        .clipShape(Capsule())
    }

    private func iconForType(_ type: String) -> String {
        switch type {
        case "code": return "chevron.left.forwardslash.chevron.right"
        case "text": return "doc.text"
        case "image": return "photo"
        case "color": return "paintpalette"
        case "url": return "link"
        case "file": return "doc"
        default: return "questionmark"
        }
    }

    private func displayNameForType(_ type: String) -> String {
        switch type {
        case "code": return NSLocalizedString("代码", comment: "Code")
        case "text": return NSLocalizedString("文本", comment: "Text")
        case "image": return NSLocalizedString("图片", comment: "Image")
        case "color": return NSLocalizedString("颜色", comment: "Color")
        case "url": return NSLocalizedString("链接", comment: "URL")
        case "file": return NSLocalizedString("文件", comment: "File")
        default: return type
        }
    }

    private func colorForType(_ type: String) -> Color {
        switch type {
        case "code": return .purple
        case "text": return .blue
        case "image": return .green
        case "color": return .orange
        case "url": return .cyan
        case "file": return .gray
        default: return .secondary
        }
    }
}

struct TypeExplanationRow: View {
    let type: String
    let icon: String
    let description: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .frame(width: 16)
                .foregroundStyle(SettingsColors.textSecondary)
            Text(type)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(SettingsColors.textPrimary)
            Text(description)
                .font(.system(size: 11))
                .foregroundStyle(SettingsColors.textSecondary)
        }
    }
}

// MARK: - Add/Edit Sheets

struct AddAppPreferenceSheet: View {
    let availableTypes: [String]
    let onSave: (String, [String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var bundleId = ""
    @State private var selectedTypes: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") { dismiss() }
                    .foregroundStyle(SettingsColors.textSecondary)
                Spacer()
                Text("添加应用配置")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                Spacer()
                Button("保存") {
                    onSave(bundleId, selectedTypes)
                    dismiss()
                }
                .foregroundStyle(SettingsColors.accent)
                .disabled(bundleId.isEmpty || selectedTypes.isEmpty)
            }
            .padding(16)

            Rectangle()
                .fill(SettingsColors.divider)
                .frame(height: 1)

            ScrollView {
                VStack(spacing: 16) {
                    SettingsCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("应用 Bundle ID")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .textCase(.uppercase)

                            TextField("com.example.app", text: $bundleId)
                                .textFieldStyle(.roundedBorder)

                            Text("可以在「活动监视器」或应用的 Info.plist 中找到 Bundle ID")
                                .font(.system(size: 11))
                                .foregroundStyle(SettingsColors.textTertiary)
                        }
                        .padding(16)
                    }

                    SettingsCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("优先类型（按选择顺序）")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .textCase(.uppercase)

                            ForEach(availableTypes, id: \.self) { type in
                                HStack {
                                    TypeBadge(type: type)
                                    if selectedTypes.contains(type), let index = selectedTypes.firstIndex(of: type) {
                                        Text("#\(index + 1)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(SettingsColors.textSecondary)
                                    }
                                    Spacer()
                                    Toggle("", isOn: Binding(
                                        get: { selectedTypes.contains(type) },
                                        set: { isOn in
                                            if isOn {
                                                selectedTypes.append(type)
                                            } else {
                                                selectedTypes.removeAll { $0 == type }
                                            }
                                        }
                                    ))
                                    .toggleStyle(.switch)
                                    .labelsHidden()
                                }
                            }

                            if !selectedTypes.isEmpty {
                                Rectangle()
                                    .fill(SettingsColors.divider)
                                    .frame(height: 1)
                                Text("优先级顺序: \(selectedTypes.joined(separator: " → "))")
                                    .font(.system(size: 11))
                                    .foregroundStyle(SettingsColors.textSecondary)
                            }
                        }
                        .padding(16)
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 420, height: 480)
        .background(SettingsColors.background)
    }
}

struct EditAppPreferenceSheet: View {
    let entry: AppPreferenceEntry
    let availableTypes: [String]
    let isBuiltIn: Bool
    let onSave: (String, [String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTypes: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") { dismiss() }
                    .foregroundStyle(SettingsColors.textSecondary)
                Spacer()
                Text("编辑应用配置")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                Spacer()
                Button("保存") {
                    onSave(entry.bundleId, selectedTypes)
                    dismiss()
                }
                .foregroundStyle(SettingsColors.accent)
                .disabled(selectedTypes.isEmpty)
            }
            .padding(16)

            Rectangle()
                .fill(SettingsColors.divider)
                .frame(height: 1)

            ScrollView {
                VStack(spacing: 16) {
                    SettingsCard {
                        HStack {
                            Text(entry.bundleId)
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(SettingsColors.textPrimary)

                            if isBuiltIn {
                                Spacer()
                                Text("内置")
                                    .font(.system(size: 10))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(SettingsColors.surfaceVariant)
                                    .foregroundStyle(SettingsColors.textSecondary)
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(16)
                    }

                    if let originalTypes = entry.originalTypes {
                        SettingsCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("原始配置")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(SettingsColors.textSecondary)
                                    .textCase(.uppercase)

                                HStack(spacing: 4) {
                                    ForEach(originalTypes, id: \.self) { type in
                                        TypeBadge(type: type)
                                    }
                                }
                            }
                            .padding(16)
                        }
                    }

                    SettingsCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("优先类型（按选择顺序）")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .textCase(.uppercase)

                            ForEach(availableTypes, id: \.self) { type in
                                HStack {
                                    TypeBadge(type: type)
                                    if selectedTypes.contains(type), let index = selectedTypes.firstIndex(of: type) {
                                        Text("#\(index + 1)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(SettingsColors.textSecondary)
                                    }
                                    Spacer()
                                    Toggle("", isOn: Binding(
                                        get: { selectedTypes.contains(type) },
                                        set: { isOn in
                                            if isOn {
                                                selectedTypes.append(type)
                                            } else {
                                                selectedTypes.removeAll { $0 == type }
                                            }
                                        }
                                    ))
                                    .toggleStyle(.switch)
                                    .labelsHidden()
                                }
                            }

                            if !selectedTypes.isEmpty {
                                Rectangle()
                                    .fill(SettingsColors.divider)
                                    .frame(height: 1)
                                Text("优先级顺序: \(selectedTypes.joined(separator: " → "))")
                                    .font(.system(size: 11))
                                    .foregroundStyle(SettingsColors.textSecondary)
                            }
                        }
                        .padding(16)
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 420, height: 520)
        .background(SettingsColors.background)
        .onAppear {
            selectedTypes = entry.types
        }
    }
}

#Preview {
    ContextAwareSettingsView()
        .frame(width: 550, height: 700)
}
