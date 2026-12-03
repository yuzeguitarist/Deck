// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import SwiftUI

struct SettingsShortcutsRow: View {
    let shortcuts: [(String, String)]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(shortcuts, id: \.0) { keys, description in
                ShortcutBadge(keys: keys, description: description)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - General Settings

import ServiceManagement

struct OCRLanguageOption: Identifiable, Hashable {
    let code: String
    let displayName: String

    var id: String { code }
}

struct GeneralSettingsView: View {
    @State private var launchAtLogin = DeckUserDefaults.launchAtLogin
    @State private var isChangingLaunchAtLogin = false
    @State private var showInMenuBar = DeckUserDefaults.showInMenuBar
    @State private var soundEnabled = DeckUserDefaults.soundEnabled
    @State private var pasteDirectly = DeckUserDefaults.pasteDirectly
    @State private var deleteConfirmation = DeckUserDefaults.deleteConfirmation
    @State private var hideDockWhenPanelActive = DeckUserDefaults.hideDockWhenPanelActive
    @State private var keepPanelAboveOtherApps = DeckUserDefaults.keepPanelAboveOtherApps
    @State private var showAmbientBar = DeckUserDefaults.showAmbientBar
    @State private var appearance = DeckUserDefaults.appearance
    @State private var layoutMode = DeckUserDefaults.layoutMode
    @State private var verticalPanelSide = DeckUserDefaults.verticalPanelSide
    @State private var cleanTrackingParams = DeckUserDefaults.cleanTrackingParams
    @State private var instantCalculation = DeckUserDefaults.instantCalculation
    @State private var searchMode = DeckUserDefaults.searchMode
    @State private var smartLineBreakRemoval = DeckUserDefaults.smartLineBreakRemoval
    @State private var smartPurePaste = DeckUserDefaults.smartPurePaste
    @State private var appLanguage = AppLanguage.current
    @State private var showRestartAlert = false
    @State private var ocrRecognitionLevel = OCRRecognitionLevel.from(DeckUserDefaults.ocrRecognitionLevel)
    @State private var ocrUsesLanguageCorrection = DeckUserDefaults.ocrUsesLanguageCorrection
    @State private var ocrMaxTextLength = DeckUserDefaults.ocrMaxTextLength
    @State private var ocrRecognitionLanguages = Set(DeckUserDefaults.ocrRecognitionLanguages)
    @State private var hasAccessibilityPermission: Bool = AXIsProcessTrusted()
    @State private var permissionTimer: Timer?

    private let ocrLanguageOptions: [OCRLanguageOption] = [
        OCRLanguageOption(
            code: "zh-Hans",
            displayName: NSLocalizedString("中文（简体）", comment: "OCR language: Simplified Chinese")
        ),
        OCRLanguageOption(
            code: "zh-Hant",
            displayName: NSLocalizedString("中文（繁体）", comment: "OCR language: Traditional Chinese")
        ),
        OCRLanguageOption(
            code: "en-US",
            displayName: NSLocalizedString("英文", comment: "OCR language: English")
        ),
        OCRLanguageOption(
            code: "de-DE",
            displayName: NSLocalizedString("德语", comment: "OCR language: German")
        ),
        OCRLanguageOption(
            code: "ja-JP",
            displayName: NSLocalizedString("日语", comment: "OCR language: Japanese")
        ),
        OCRLanguageOption(
            code: "ko-KR",
            displayName: NSLocalizedString("韩语", comment: "OCR language: Korean")
        )
    ]

    private var selectedOCRLanguageCodes: [String] {
        ocrLanguageOptions.compactMap { option in
            ocrRecognitionLanguages.contains(option.code) ? option.code : nil
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { newValue in
                setLaunchAtLogin(newValue)
            }
        )
    }

    private var launchAtLoginSystemState: Bool {
        switch SMAppService.mainApp.status {
        case .enabled, .requiresApproval:
            return true
        case .notRegistered, .notFound:
            return false
        @unknown default:
            return false
        }
    }

    private func applyOCRLanguages() {
        DeckUserDefaults.ocrRecognitionLanguages = selectedOCRLanguageCodes
    }

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsCard {
                    SettingsSection(NSLocalizedString("启动", comment: "Settings section: Launch")) {
                        SettingsToggleRow(
                            icon: "power",
                            iconColor: .green,
                            title: NSLocalizedString("开机自启动", comment: "Launch at login"),
                            subtitle: NSLocalizedString("登录系统时自动启动 Deck", comment: "Launch at login subtitle"),
                            isOn: launchAtLoginBinding
                        )
                        .disabled(isChangingLaunchAtLogin)

                        SettingsToggleRow(
                            icon: "menubar.rectangle",
                            iconColor: .blue,
                            title: NSLocalizedString("显示菜单栏图标", comment: "Show menu bar icon"),
                            subtitle: NSLocalizedString("关闭后仍可通过快捷键呼出 Deck", comment: "Show menu bar icon subtitle"),
                            isOn: $showInMenuBar,
                            showDivider: false
                        )
                        .onChange(of: showInMenuBar) { _, newValue in
                            DeckUserDefaults.showInMenuBar = newValue
                            AppDelegate.shared?.setMenuBarIconVisible(newValue)
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("外观", comment: "Settings section: Appearance")) {
                        SettingsPickerRow(
                            icon: "circle.lefthalf.filled",
                            iconColor: .purple,
                            title: NSLocalizedString("主题", comment: "Theme"),
                            selection: $appearance,
                            options: AppearanceMode.allCases.map { ($0.rawValue, $0.displayName) }
                        )
                        .onChange(of: appearance) { _, newValue in
                            DeckUserDefaults.appearance = newValue
                            applyAppearance(newValue)
                        }

                        SettingsPickerRow(
                            icon: "globe",
                            iconColor: .blue,
                            title: NSLocalizedString("语言", comment: "Language"),
                            selection: $appLanguage,
                            options: AppLanguage.allCases.map { ($0, $0.displayName) }
                        )
                        .onChange(of: appLanguage) { _, newValue in
                            newValue.apply()
                            showRestartAlert = true
                        }

                        SettingsPickerRow(
                            icon: "rectangle.split.2x1",
                            iconColor: .indigo,
                            title: NSLocalizedString("布局模式", comment: "Layout mode"),
                            selection: $layoutMode,
                            options: LayoutMode.allCases.map { ($0.rawValue, $0.displayName) },
                            showDivider: layoutMode == LayoutMode.vertical.rawValue
                        )
                        .onChange(of: layoutMode) { _, newValue in
                            DeckUserDefaults.layoutMode = newValue
                            DeckViewModel.shared.layoutMode = LayoutMode(rawValue: newValue) ?? .horizontal
                            DeckViewModel.shared.verticalPanelSide = VerticalPanelSide(rawValue: verticalPanelSide) ?? .right
                            // Close the panel so the user reopens it and the new layout applies
                            if MainWindowController.shared.window?.isVisible == true {
                                MainWindowController.shared.setPresented(false, animated: true)
                            }
                        }

                        if layoutMode == LayoutMode.vertical.rawValue {
                            SettingsPickerRow(
                                icon: "arrow.left.and.right",
                                iconColor: .teal,
                                title: NSLocalizedString("竖版停靠", comment: "Vertical panel side"),
                                selection: $verticalPanelSide,
                                options: VerticalPanelSide.allCases.map { ($0.rawValue, $0.displayName) },
                                showDivider: false
                            )
                            .onChange(of: verticalPanelSide) { _, newValue in
                                DeckUserDefaults.verticalPanelSide = newValue
                                DeckViewModel.shared.verticalPanelSide = VerticalPanelSide(rawValue: newValue) ?? .right
                                if MainWindowController.shared.window?.isVisible == true {
                                    MainWindowController.shared.setPresented(false, animated: true)
                                }
                            }
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("行为", comment: "Settings section: Behavior")) {
                        SettingsToggleRow(
                            icon: "speaker.wave.2",
                            iconColor: .orange,
                            title: NSLocalizedString("复制时播放声音", comment: "Play sound on copy"),
                            isOn: $soundEnabled
                        )
                        .onChange(of: soundEnabled) { _, newValue in
                            DeckUserDefaults.soundEnabled = newValue
                        }

                        SettingsToggleRow(
                            icon: "cursorarrow.click.2",
                            iconColor: .blue,
                            title: NSLocalizedString("双击直接粘贴", comment: "Double click to paste"),
                            subtitle: NSLocalizedString("双击条目直接粘贴到当前应用", comment: "Double click to paste subtitle"),
                            isOn: $pasteDirectly
                        )
                        .onChange(of: pasteDirectly) { _, newValue in
                            DeckUserDefaults.pasteDirectly = newValue
                        }

                        SettingsToggleRow(
                            icon: "rectangle.stack",
                            iconColor: .teal,
                            title: NSLocalizedString("打开面板时隐藏 Dock", comment: "Hide Dock when panel is active"),
                            subtitle: NSLocalizedString("避免 Dock 随鼠标放大", comment: "Prevent Dock magnification under cursor"),
                            isOn: $hideDockWhenPanelActive
                        )
                        .onChange(of: hideDockWhenPanelActive) { _, newValue in
                            DeckUserDefaults.hideDockWhenPanelActive = newValue
                        }

                        SettingsToggleRow(
                            icon: "square.3.layers.3d.down.right",
                            iconColor: .indigo,
                            title: NSLocalizedString("面板始终置顶", comment: "Keep panel above other apps"),
                            subtitle: NSLocalizedString("关闭后，Yoink 这类悬浮工具可以显示在 Deck 上方", comment: "Allow other floating apps above Deck"),
                            isOn: $keepPanelAboveOtherApps
                        )
                        .onChange(of: keepPanelAboveOtherApps) { _, newValue in
                            DeckUserDefaults.keepPanelAboveOtherApps = newValue
                            MainWindowController.shared.applyWindowLevelPreference()
                            PreviewWindowController.shared.applyWindowLevelPreference()
                        }

                        SettingsToggleRow(
                            icon: "trash",
                            iconColor: .gray,
                            title: NSLocalizedString("删除确认", comment: "Delete confirmation"),
                            subtitle: NSLocalizedString("删除记录时是否弹窗确认", comment: "Delete confirmation subtitle"),
                            isOn: $deleteConfirmation
                        )
                        .onChange(of: deleteConfirmation) { _, newValue in
                            DeckUserDefaults.deleteConfirmation = newValue
                        }

                        SettingsToggleRow(
                            icon: "sparkles",
                            iconColor: .purple,
                            title: NSLocalizedString("氛围栏", comment: "Ambient bar toggle"),
                            subtitle: NSLocalizedString("在底部展示 ASCII 动态艺术", comment: "Show ASCII art animation at the bottom"),
                            isOn: $showAmbientBar,
                            showDivider: false
                        )
                        .onChange(of: showAmbientBar) { _, newValue in
                            DeckUserDefaults.showAmbientBar = newValue
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("辅助功能权限", comment: "Settings section: Accessibility Permission")) {
                        SettingsRow(
                            icon: hasAccessibilityPermission ? "checkmark.shield.fill" : "shield.slash",
                            iconColor: hasAccessibilityPermission ? .green : .orange,
                            title: NSLocalizedString("辅助功能权限", comment: "Accessibility permission"),
                            subtitle: hasAccessibilityPermission
                                ? NSLocalizedString("已授权，可以直接粘贴内容到其它应用", comment: "Accessibility granted")
                                : NSLocalizedString("未授权，仅能复制内容到剪贴板", comment: "Accessibility not granted"),
                            showDivider: false
                        ) {
                            if hasAccessibilityPermission {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .font(.system(size: 20))
                            } else {
                                Button(NSLocalizedString("去设置", comment: "Go to settings")) {
                                    openAccessibilitySettings()
                                }
                            }
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("搜索", comment: "Settings section: Search")) {
                        SettingsRow(title: NSLocalizedString("搜索模式", comment: "Search mode")) {
                            SettingsMenuPicker(
                                selection: $searchMode,
                                options: [
                                    (.exact, SearchMode.exact.displayName),
                                    (.mixed, String(localized: "SearchMode.keyword")),
                                    (.semantic, String(localized: "SearchMode.hybrid"))
                                ],
                                unlistedSelectionTitle: searchMode.displayName
                            )
                        }
                        .onChange(of: searchMode) { _, newValue in
                            DeckUserDefaults.searchMode = newValue
                            if DeckDataStore.shared.isPanelActive {
                                DeckViewModel.shared.onSearchChanged()
                            }
                        }

                        let description = switch searchMode {
                        case .mixed: String(localized: "SearchMode.keyword.description")
                        case .semantic: String(localized: "SearchMode.hybrid.description")
                        default: searchMode.description
                        }
                        SettingsHintRow(description, showDivider: false)
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("智能功能", comment: "Settings section: Smart Features")) {
                        SettingsToggleRow(
                            icon: "link.badge.plus",
                            iconColor: .cyan,
                            title: NSLocalizedString("自动净化链接追踪参数", comment: "Clean tracking params"),
                            subtitle: NSLocalizedString("移除 utm_source、fbclid 等", comment: "Clean tracking params subtitle"),
                            isOn: $cleanTrackingParams
                        )
                        .onChange(of: cleanTrackingParams) { _, newValue in
                            DeckUserDefaults.cleanTrackingParams = newValue
                        }

                        SettingsToggleRow(
                            icon: "text.alignleft",
                            iconColor: .indigo,
                            title: String(localized: "SmartLineBreakRemoval.title"),
                            subtitle: String(localized: "SmartLineBreakRemoval.description"),
                            isOn: $smartLineBreakRemoval
                        )
                        .onChange(of: smartLineBreakRemoval) { _, newValue in
                            DeckUserDefaults.smartLineBreakRemoval = newValue
                        }

                        SettingsToggleRow(
                            icon: "doc.plaintext",
                            iconColor: .mint,
                            title: String(localized: "SmartPurePaste.title"),
                            subtitle: String(localized: "SmartPurePaste.description"),
                            isOn: $smartPurePaste
                        )
                        .onChange(of: smartPurePaste) { _, newValue in
                            DeckUserDefaults.smartPurePaste = newValue
                        }

                        SettingsToggleRow(
                            icon: "function",
                            iconColor: .orange,
                            title: NSLocalizedString("即时数学计算", comment: "Instant calculation"),
                            subtitle: NSLocalizedString("自动显示计算结果（如 128*24 = 3072）", comment: "Instant calculation subtitle"),
                            isOn: $instantCalculation,
                            showDivider: false
                        )
                        .onChange(of: instantCalculation) { _, newValue in
                            DeckUserDefaults.instantCalculation = newValue
                            Task {
                                await SmartContentCache.shared.clearAll()
                            }
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("OCR 识别", comment: "Settings section: OCR")) {
                        SettingsPickerRow(
                            icon: "text.viewfinder",
                            iconColor: .indigo,
                            title: NSLocalizedString("识别精度", comment: "OCR recognition level"),
                            subtitle: NSLocalizedString("精度越高，速度越慢", comment: "OCR recognition level subtitle"),
                            selection: $ocrRecognitionLevel,
                            options: OCRRecognitionLevel.allCases.map { ($0, $0.displayName) }
                        )
                        .onChange(of: ocrRecognitionLevel) { _, newValue in
                            DeckUserDefaults.ocrRecognitionLevel = newValue.rawValue
                        }

                        SettingsToggleRow(
                            icon: "textformat.abc",
                            iconColor: .teal,
                            title: NSLocalizedString("文字校正", comment: "OCR language correction"),
                            subtitle: NSLocalizedString("使用系统语言模型校正识别结果", comment: "OCR language correction subtitle"),
                            isOn: $ocrUsesLanguageCorrection
                        )
                        .onChange(of: ocrUsesLanguageCorrection) { _, newValue in
                            DeckUserDefaults.ocrUsesLanguageCorrection = newValue
                        }

                        SettingsRow(
                            icon: "text.badge.plus",
                            iconColor: .orange,
                            title: NSLocalizedString("最大文本长度", comment: "OCR max text length"),
                            subtitle: NSLocalizedString("限制 OCR 写入的字符数量", comment: "OCR max text length subtitle"),
                            showDivider: false
                        ) {
                            SettingsNumberField(value: $ocrMaxTextLength)
                                .frame(width: 60)
                        }
                        .onChange(of: ocrMaxTextLength) { _, newValue in
                            let clamped = max(1, newValue)
                            if clamped != newValue {
                                ocrMaxTextLength = clamped
                            }
                            DeckUserDefaults.ocrMaxTextLength = clamped
                        }
                    }

                    SettingsSection(NSLocalizedString("识别语言", comment: "OCR recognition languages")) {
                        ForEach(Array(ocrLanguageOptions.enumerated()), id: \.element) { index, option in
                            let isLast = index == ocrLanguageOptions.count - 1
                            SettingsToggleRow(
                                icon: "globe",
                                iconColor: .blue,
                                title: option.displayName,
                                isOn: Binding(
                                    get: { ocrRecognitionLanguages.contains(option.code) },
                                    set: { isOn in
                                        if isOn {
                                            ocrRecognitionLanguages.insert(option.code)
                                        } else {
                                            ocrRecognitionLanguages.remove(option.code)
                                        }
                                        applyOCRLanguages()
                                    }
                                ),
                                showDivider: !isLast
                            )
                        }

                        SettingsHintRow(
                            NSLocalizedString("未选择语言时使用系统默认", comment: "OCR languages hint"),
                            showDivider: false
                        )
                    }
                }

            }
        }
        .onAppear {
            syncLaunchAtLoginState()
            refreshPermissionStatus()
            startPermissionTimer()
        }
        .onDisappear {
            stopPermissionTimer()
        }
        .alert(NSLocalizedString("需要重启应用", comment: "Restart required alert title"), isPresented: $showRestartAlert) {
            Button(NSLocalizedString("稍后重启", comment: "Restart later")) { }
            Button(NSLocalizedString("立即重启", comment: "Restart now")) {
                restartApp()
            }
        } message: {
            Text(NSLocalizedString("语言设置将在重启应用后生效", comment: "Restart required message"))
        }
    }

    private func restartApp() {
        let bundleURL = Bundle.main.bundleURL
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", bundleURL.path]
        do {
            try task.run()
        } catch {
            log.error("Failed to relaunch app: \(error.localizedDescription)")
        }
        NSApp.terminate(nil)
    }
    
    private func syncLaunchAtLoginState() {
        let systemState = launchAtLoginSystemState
        if systemState != launchAtLogin {
            launchAtLogin = systemState
        }
        DeckUserDefaults.launchAtLogin = systemState
    }
    
    private func applyAppearance(_ mode: Int) {
        let appearanceMode = AppearanceMode(rawValue: mode) ?? .system
        DispatchQueue.main.async {
            switch appearanceMode {
            case .system:
                NSApp.appearance = nil
            case .light:
                NSApp.appearance = NSAppearance(named: .aqua)
            case .dark:
                NSApp.appearance = NSAppearance(named: .darkAqua)
            }
        }
    }
    
    private func setLaunchAtLogin(_ enabled: Bool) {
        guard !isChangingLaunchAtLogin else { return }

        launchAtLogin = enabled
        isChangingLaunchAtLogin = true
        defer { isChangingLaunchAtLogin = false }

        guard launchAtLoginSystemState != enabled else {
            DeckUserDefaults.launchAtLogin = enabled
            return
        }

        do {
            if enabled {
                try SMAppService.mainApp.register()
                log.info("Registered for launch at login")
            } else {
                try SMAppService.mainApp.unregister()
                log.info("Unregistered from launch at login")
            }
            syncLaunchAtLoginState()
        } catch {
            log.error("Failed to set launch at login: \(error)")
            // Do not blindly flip the toggle. After app replacement/version
            // changes, ServiceManagement may already be in the requested state
            // or may be waiting for user approval. Reflect the real status once
            // instead of feeding another programmatic state change back into
            // register()/unregister().
            syncLaunchAtLoginState()
        }
    }

    // MARK: - Accessibility Settings

    private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated {
                    refreshPermissionStatus()
                }
            }
        }
    }

    private func refreshPermissionStatus() {
        hasAccessibilityPermission = AXIsProcessTrusted()
    }

    private func startPermissionTimer() {
        stopPermissionTimer()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
            // Timer runs on the main runloop; avoid spawning a Task every tick.
            MainActor.assumeIsolated {
                refreshPermissionStatus()
            }
        }
        // Allow the system to coalesce wake-ups.
        permissionTimer?.tolerance = 1.0
    }

    private func stopPermissionTimer() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }
}

#Preview {
    SettingsView()
        .environmentObject(SettingsNavigationState.shared)
        .frame(width: 780, height: 560)
}
