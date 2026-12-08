// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Context-aware settings: the switch, and the apps whose preferred content the user chose.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContextAwareSettingsView: View {
    @State private var isEnabled = DeckUserDefaults.contextAwareEnabled
    @State private var preferences = DeckUserDefaults.userAppTypePreferences
    private let builtInCount = ContextAwareService.shared.getBuiltInPreferences().count

    private static let contentTypes: [(String, String, String)] = [
        ("code", NSLocalizedString("代码片段", comment: "Code snippet"), "chevron.left.forwardslash.chevron.right"),
        ("text", NSLocalizedString("纯文本", comment: "Plain text"), "doc.text"),
        ("image", NSLocalizedString("图片", comment: "Image"), "photo"),
        ("color", NSLocalizedString("颜色值", comment: "Color value"), "paintpalette"),
        ("url", NSLocalizedString("网址链接", comment: "URL"), "link"),
        ("file", NSLocalizedString("文件路径", comment: "File path"), "doc")
    ]

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .contextAware,
                subtitle: NSLocalizedString("在 Xcode 中优先显示代码，在 Photoshop 中优先显示图片和颜色", comment: "Prioritize code in Xcode, images and colors in Photoshop")
            )

            SettingsSection(
                NSLocalizedString("功能设置", comment: "Feature Settings"),
                footer: String.localizedStringWithFormat(NSLocalizedString("已为 %d 个常用 App 预设偏好。", comment: "Context aware: built-in app count"), builtInCount)
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("启用上下文感知", comment: "Enable Context Aware"),
                    isOn: $isEnabled,
                    showDivider: false
                )
                .onChange(of: isEnabled) { _, newValue in
                    DeckUserDefaults.contextAwareEnabled = newValue
                }
            }

            SettingsSection(
                NSLocalizedString("App 偏好", comment: "App Preferences"),
                footer: NSLocalizedString("你的偏好优先于预设偏好。", comment: "User changes override built-in configuration")
            ) {
                ForEach(preferences.keys.sorted(by: appNameOrder), id: \.self) { bundleID in
                    appRow(bundleID)
                }

                Button {
                    addApp()
                } label: {
                    SettingsAddRowLabel(title: NSLocalizedString("添加 App", comment: "Add app"))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func appRow(_ bundleID: String) -> some View {
        let types = preferences[bundleID] ?? []
        return SettingsItemRow(
            icon: SettingsItemIcon(source: .app(bundleIdentifier: bundleID, path: nil, fallbackSymbol: "app.fill")),
            title: Self.appName(bundleID),
            subtitle: bundleID
        ) {
            HStack(spacing: 6) {
                SettingsMenuTrigger(
                    alignment: .trailing,
                    offset: SettingsQuietButtonStyle.horizontalPadding - SettingsMenuMetrics.textInset,
                    entries: { typeEntries(for: bundleID) }
                ) { isOpen in
                    HStack(spacing: 5) {
                        Text(summary(of: types))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(SettingsColors.textSecondary)
                    }
                    .font(.system(size: SettingsMetrics.titleFontSize))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .padding(.horizontal, SettingsQuietButtonStyle.horizontalPadding)
                    .frame(height: SettingsQuietButtonStyle.height)
                    .background {
                        RoundedRectangle(cornerRadius: SettingsQuietButtonStyle.cornerRadius, style: .continuous)
                            .fill(isOpen ? SettingsColors.controlPressed : .clear)
                    }
                }
                .fixedSize()

                SettingsIconButton(systemName: "minus.circle", help: NSLocalizedString("恢复默认", comment: "Restore default shortcut")) {
                    remove(bundleID)
                }
            }
        }
    }

    private func summary(of types: [String]) -> String {
        let names = types.compactMap { type in Self.contentTypes.first { $0.0 == type }?.1 }
        return names.isEmpty ? "—" : names.joined(separator: NSLocalizedString("、", comment: "List separator"))
    }

    /// Order matters: the first type is shown first, so the menu keeps the order types were picked in.
    private func typeEntries(for bundleID: String) -> [SettingsMenuEntry] {
        let current = preferences[bundleID] ?? []
        return Self.contentTypes.map { type, title, symbol in
            .item(title, icon: .symbol(symbol), isChecked: current.contains(type), keepsMenuOpen: true) {
                var updated = preferences[bundleID] ?? []
                if let index = updated.firstIndex(of: type) {
                    guard updated.count > 1 else { return }
                    updated.remove(at: index)
                } else {
                    updated.append(type)
                }
                save(updated, for: bundleID)
            }
        }
    }

    private func save(_ types: [String], for bundleID: String) {
        preferences[bundleID] = types
        DeckUserDefaults.userAppTypePreferences = preferences
        ContextAwareService.shared.setUserOverride(bundleId: bundleID, types: types)
    }

    private func remove(_ bundleID: String) {
        preferences.removeValue(forKey: bundleID)
        DeckUserDefaults.userAppTypePreferences = preferences
        ContextAwareService.shared.removeUserOverride(bundleId: bundleID)
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let bundleID = Bundle(url: url)?.bundleIdentifier, preferences[bundleID] == nil else { continue }
            let builtIn = ContextAwareService.shared.getBuiltInPreferences()[bundleID]
            save(builtIn ?? ["text"], for: bundleID)
        }
    }

    private func appNameOrder(_ lhs: String, _ rhs: String) -> Bool {
        Self.appName(lhs).localizedCaseInsensitiveCompare(Self.appName(rhs)) == .orderedAscending
    }

    private static func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}
