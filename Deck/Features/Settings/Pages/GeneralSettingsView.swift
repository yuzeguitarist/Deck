// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

// MARK: - General Settings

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
        SettingsPage {
            SettingsSection(NSLocalizedString("启动", comment: "Settings section: Launch")) {
                SettingsToggleRow(
                    title: NSLocalizedString("开机自启动", comment: "Launch at login"),
                    subtitle: NSLocalizedString("登录系统时自动启动 Deck", comment: "Launch at login subtitle"),
                    isOn: launchAtLoginBinding
                )
                .disabled(isChangingLaunchAtLogin)

                SettingsToggleRow(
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

            SettingsSection(NSLocalizedString("外观", comment: "Settings section: Appearance")) {
                SettingsPickerRow(
                    title: NSLocalizedString("主题", comment: "Theme"),
                    selection: $appearance,
                    options: AppearanceMode.allCases.map { ($0.rawValue, $0.displayName) }
                )
                .onChange(of: appearance) { _, newValue in
                    DeckUserDefaults.appearance = newValue
                    applyAppearance(newValue)
                }

                SettingsPickerRow(
                    title: NSLocalizedString("语言", comment: "Language"),
                    selection: $appLanguage,
                    options: AppLanguage.allCases.map { ($0, $0.displayName) }
                )
                .onChange(of: appLanguage) { _, newValue in
                    newValue.apply()
                    showRestartAlert = true
                }

                SettingsPickerRow(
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

            SettingsSection(NSLocalizedString("行为", comment: "Settings section: Behavior")) {
                SettingsToggleRow(
                    title: NSLocalizedString("复制时播放声音", comment: "Play sound on copy"),
                    isOn: $soundEnabled
                )
                .onChange(of: soundEnabled) { _, newValue in
                    DeckUserDefaults.soundEnabled = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("双击直接粘贴", comment: "Double click to paste"),
                    subtitle: NSLocalizedString("双击条目直接粘贴到当前应用", comment: "Double click to paste subtitle"),
                    isOn: $pasteDirectly
                )
                .onChange(of: pasteDirectly) { _, newValue in
                    DeckUserDefaults.pasteDirectly = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("打开面板时隐藏 Dock", comment: "Hide Dock when panel is active"),
                    subtitle: NSLocalizedString("避免 Dock 随鼠标放大", comment: "Prevent Dock magnification under cursor"),
                    isOn: $hideDockWhenPanelActive
                )
                .onChange(of: hideDockWhenPanelActive) { _, newValue in
                    DeckUserDefaults.hideDockWhenPanelActive = newValue
                }

                SettingsToggleRow(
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
                    title: NSLocalizedString("删除确认", comment: "Delete confirmation"),
                    subtitle: NSLocalizedString("删除记录时是否弹窗确认", comment: "Delete confirmation subtitle"),
                    isOn: $deleteConfirmation
                )
                .onChange(of: deleteConfirmation) { _, newValue in
                    DeckUserDefaults.deleteConfirmation = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("氛围栏", comment: "Ambient bar toggle"),
                    subtitle: NSLocalizedString("在底部展示 ASCII 动态艺术", comment: "Show ASCII art animation at the bottom"),
                    isOn: $showAmbientBar,
                    showDivider: false
                )
                .onChange(of: showAmbientBar) { _, newValue in
                    DeckUserDefaults.showAmbientBar = newValue
                }
            }

            SettingsSection(NSLocalizedString("辅助功能权限", comment: "Settings section: Accessibility Permission")) {
                SettingsRow(
                    title: NSLocalizedString("辅助功能权限", comment: "Accessibility permission"),
                    subtitle: hasAccessibilityPermission
                        ? NSLocalizedString("已授权，可以直接粘贴内容到其它应用", comment: "Accessibility granted")
                        : NSLocalizedString("未授权，仅能复制内容到剪贴板", comment: "Accessibility not granted"),
                    showDivider: false
                ) {
                    if hasAccessibilityPermission {
                        SettingsStatusLabel(state: .on, text: NSLocalizedString("已开启", comment: "Settings: permission granted state"))
                    } else {
                        Button(NSLocalizedString("去设置", comment: "Go to settings")) {
                            openAccessibilitySettings()
                        }
                        .buttonStyle(SettingsButtonStyle())
                    }
                }
            }

            SettingsSection(
                NSLocalizedString("搜索", comment: "Settings section: Search"),
                footer: searchModeDescription
            ) {
                SettingsRow(title: NSLocalizedString("搜索模式", comment: "Search mode"), showDivider: false) {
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
            }

            SettingsSection(NSLocalizedString("智能功能", comment: "Settings section: Smart Features")) {
                SettingsToggleRow(
                    title: NSLocalizedString("自动净化链接追踪参数", comment: "Clean tracking params"),
                    subtitle: NSLocalizedString("移除 utm_source、fbclid 等", comment: "Clean tracking params subtitle"),
                    isOn: $cleanTrackingParams
                )
                .onChange(of: cleanTrackingParams) { _, newValue in
                    DeckUserDefaults.cleanTrackingParams = newValue
                }

                SettingsToggleRow(
                    title: String(localized: "SmartLineBreakRemoval.title"),
                    subtitle: String(localized: "SmartLineBreakRemoval.description"),
                    isOn: $smartLineBreakRemoval
                )
                .onChange(of: smartLineBreakRemoval) { _, newValue in
                    DeckUserDefaults.smartLineBreakRemoval = newValue
                }

                SettingsToggleRow(
                    title: String(localized: "SmartPurePaste.title"),
                    subtitle: String(localized: "SmartPurePaste.description"),
                    isOn: $smartPurePaste
                )
                .onChange(of: smartPurePaste) { _, newValue in
                    DeckUserDefaults.smartPurePaste = newValue
                }

                SettingsToggleRow(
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

            SettingsSection(NSLocalizedString("OCR 识别", comment: "Settings section: OCR")) {
                SettingsPickerRow(
                    title: NSLocalizedString("识别精度", comment: "OCR recognition level"),
                    subtitle: NSLocalizedString("精度越高，速度越慢", comment: "OCR recognition level subtitle"),
                    selection: $ocrRecognitionLevel,
                    options: OCRRecognitionLevel.allCases.map { ($0, $0.displayName) }
                )
                .onChange(of: ocrRecognitionLevel) { _, newValue in
                    DeckUserDefaults.ocrRecognitionLevel = newValue.rawValue
                }

                SettingsRow(
                    title: NSLocalizedString("识别语言", comment: "OCR recognition languages"),
                    subtitle: NSLocalizedString("未选择语言时使用系统默认", comment: "OCR languages hint")
                ) {
                    ocrLanguagesMenu
                }

                SettingsToggleRow(
                    title: NSLocalizedString("文字校正", comment: "OCR language correction"),
                    subtitle: NSLocalizedString("使用系统语言模型校正识别结果", comment: "OCR language correction subtitle"),
                    isOn: $ocrUsesLanguageCorrection
                )
                .onChange(of: ocrUsesLanguageCorrection) { _, newValue in
                    DeckUserDefaults.ocrUsesLanguageCorrection = newValue
                }

                SettingsRow(
                    title: NSLocalizedString("最大文本长度", comment: "OCR max text length"),
                    subtitle: NSLocalizedString("限制 OCR 写入的字符数量", comment: "OCR max text length subtitle"),
                    showDivider: false
                ) {
                    SettingsNumberField(value: $ocrMaxTextLength)
                        .frame(width: 72)
                }
                .onChange(of: ocrMaxTextLength) { _, newValue in
                    let clamped = max(1, newValue)
                    if clamped != newValue {
                        ocrMaxTextLength = clamped
                    }
                    DeckUserDefaults.ocrMaxTextLength = clamped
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

    private var searchModeDescription: String {
        switch searchMode {
        case .mixed: return String(localized: "SearchMode.keyword.description")
        case .semantic: return String(localized: "SearchMode.hybrid.description")
        default: return searchMode.description
        }
    }

    /// Several languages can be on at once; the menu stays open while they change.
    private var ocrLanguagesMenu: some View {
        let selected = ocrLanguageOptions.filter { ocrRecognitionLanguages.contains($0.code) }
        let summary = selected.isEmpty
            ? NSLocalizedString("跟随系统", comment: "Appearance: follow system")
            : selected.map(\.displayName).joined(separator: NSLocalizedString("、", comment: "List separator"))
        return SettingsMenuTrigger(
            offset: SettingsQuietButtonStyle.horizontalPadding - SettingsMenuMetrics.textInset,
            entries: {
                ocrLanguageOptions.map { option in
                    .item(
                        option.displayName,
                        isChecked: ocrRecognitionLanguages.contains(option.code),
                        keepsMenuOpen: true
                    ) {
                        if ocrRecognitionLanguages.contains(option.code) {
                            ocrRecognitionLanguages.remove(option.code)
                        } else {
                            ocrRecognitionLanguages.insert(option.code)
                        }
                        applyOCRLanguages()
                    }
                }
            }
        ) { isOpen in
            HStack(spacing: 5) {
                Text(summary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 220, alignment: .trailing)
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
