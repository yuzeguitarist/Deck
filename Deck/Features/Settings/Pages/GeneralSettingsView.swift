// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

// MARK: - General Settings

struct OCRLanguageOption: Identifiable, Hashable {
    let code: String
    let displayName: String

    var id: String { code }
}

struct GeneralSettingsView: View {
    @State private var launchAtLogin = LaunchAtLogin.isOn
    @State private var staysActiveInBackground = BackgroundActivity.isOn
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
    @State private var usesCompactRows = DeckUserDefaults.usesCompactRows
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
    @State private var pastePermission = PastePermission.current
    @State private var isInputMonitoringMissing = InputMonitoringPermission.isMissing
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

    private func applyOCRLanguages() {
        DeckUserDefaults.ocrRecognitionLanguages = selectedOCRLanguageCodes
    }

    var body: some View {
        SettingsPage {
            SettingsSection(NSLocalizedString("启动", comment: "Settings section: Launch")) {
                SettingsToggleRow(
                    title: NSLocalizedString("登录时打开", comment: "Launch at login"),
                    isOn: Binding(get: { launchAtLogin }, set: { launchAtLogin = LaunchAtLogin.set($0) })
                )

                SettingsToggleRow(
                    title: NSLocalizedString("在后台保持活跃", comment: "Setting that keeps macOS from slowing Deck down in the background"),
                    subtitle: NSLocalizedString("避免 macOS 在后台减慢 Deck，及时保存复制的内容", comment: "Stay active in the background: explanation"),
                    isOn: $staysActiveInBackground
                )
                .onChange(of: staysActiveInBackground) { _, newValue in
                    BackgroundActivity.isOn = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("在菜单栏中显示", comment: "Show menu bar icon"),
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
                        options: VerticalPanelSide.allCases.map { ($0.rawValue, $0.displayName) }
                    )
                    .onChange(of: verticalPanelSide) { _, newValue in
                        DeckUserDefaults.verticalPanelSide = newValue
                        DeckViewModel.shared.verticalPanelSide = VerticalPanelSide(rawValue: newValue) ?? .right
                        if MainWindowController.shared.window?.isVisible == true {
                            MainWindowController.shared.setPresented(false, animated: true)
                        }
                    }

                    SettingsToggleRow(
                        title: NSLocalizedString("紧凑列表", comment: "Vertical panel: one line per item"),
                        subtitle: NSLocalizedString("每条记录只显示一行", comment: "Vertical panel: one line per item, subtitle"),
                        isOn: $usesCompactRows,
                        showDivider: false
                    )
                    .onChange(of: usesCompactRows) { _, newValue in
                        DeckUserDefaults.usesCompactRows = newValue
                        DeckViewModel.shared.usesCompactRows = newValue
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
                    title: NSLocalizedString("连按以粘贴", comment: "Double click to paste"),
                    subtitle: NSLocalizedString("连按记录以粘贴到当前 App", comment: "Double click to paste subtitle"),
                    isOn: $pasteDirectly
                )
                .onChange(of: pasteDirectly) { _, newValue in
                    DeckUserDefaults.pasteDirectly = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("打开面板时隐藏 Dock", comment: "Hide Dock when panel is active"),
                    isOn: $hideDockWhenPanelActive
                )
                .onChange(of: hideDockWhenPanelActive) { _, newValue in
                    DeckUserDefaults.hideDockWhenPanelActive = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("将面板保持在最前", comment: "Keep panel above other apps"),
                    subtitle: NSLocalizedString("在其他 App 的浮动窗口上方显示面板", comment: "Allow other floating apps above Deck"),
                    isOn: $keepPanelAboveOtherApps
                )
                .onChange(of: keepPanelAboveOtherApps) { _, newValue in
                    DeckUserDefaults.keepPanelAboveOtherApps = newValue
                    MainWindowController.shared.applyWindowLevelPreference()
                    PreviewWindowController.shared.applyWindowLevelPreference()
                }

                SettingsToggleRow(
                    title: NSLocalizedString("删除前询问", comment: "Delete confirmation"),
                    isOn: $deleteConfirmation
                )
                .onChange(of: deleteConfirmation) { _, newValue in
                    DeckUserDefaults.deleteConfirmation = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("氛围栏", comment: "Ambient bar toggle"),
                    subtitle: NSLocalizedString("在面板底部显示 ASCII 动画", comment: "Show ASCII art animation at the bottom"),
                    isOn: $showAmbientBar,
                    showDivider: false
                )
                .onChange(of: showAmbientBar) { _, newValue in
                    DeckUserDefaults.showAmbientBar = newValue
                }
            }

            SettingsSection(NSLocalizedString("权限", comment: "Settings section: permissions")) {
                SettingsRow(
                    title: AccessibilityPermission.listName,
                    subtitle: permissionSubtitle,
                ) {
                    if pastePermission == .granted {
                        SettingsStatusLabel(state: .on, text: NSLocalizedString("已开启", comment: "Settings: permission granted state"))
                    } else {
                        Button(NSLocalizedString("打开设置", comment: "Go to settings")) {
                            AccessibilityGuide.shared.start(onGranted: refreshPermissionStatus)
                        }
                        .buttonStyle(SettingsButtonStyle())
                    }
                }

                if isInputMonitoringMissing {
                    SettingsRow(
                        title: InputMonitoringPermission.listName,
                        subtitle: NSLocalizedString(
                            "若要使用队列粘贴、粘贴栈、以键入方式粘贴和光标助手，请允许 Deck",
                            comment: "Input Monitoring not granted, and macOS refuses the keys without it"
                        )
                    ) {
                        Button(NSLocalizedString("启用", comment: "Input Monitoring permission: button that turns it on")) {
                            Task {
                                await InputMonitoringPermission.allow()
                                refreshPermissionStatus()
                            }
                        }
                        .buttonStyle(SettingsButtonStyle())
                    }
                }

                SettingsLinkRow(
                    title: NSLocalizedString("疑难解答", comment: "Settings: link to the troubleshooting guide, below the permissions"),
                    opensExternally: true,
                    showDivider: false
                ) {
                    NSWorkspace.shared.open(DeckSupportLinks.docs("reference/troubleshooting"))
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
                    title: NSLocalizedString("移除链接跟踪", comment: "Clean tracking params"),
                    subtitle: NSLocalizedString("移除链接中的 utm_source 和 fbclid 等参数", comment: "Clean tracking params subtitle"),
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
                    title: NSLocalizedString("即时计算", comment: "Instant calculation"),
                    subtitle: NSLocalizedString("显示算式的结果，例如 128*24 = 3072", comment: "Instant calculation subtitle"),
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

            SettingsSection(NSLocalizedString("文字识别", comment: "Settings section: OCR")) {
                SettingsPickerRow(
                    title: NSLocalizedString("识别精度", comment: "OCR recognition level"),
                    subtitle: NSLocalizedString("精度越高，识别速度越慢", comment: "OCR recognition level subtitle"),
                    selection: $ocrRecognitionLevel,
                    options: OCRRecognitionLevel.allCases.map { ($0, $0.displayName) }
                )
                .onChange(of: ocrRecognitionLevel) { _, newValue in
                    DeckUserDefaults.ocrRecognitionLevel = newValue.rawValue
                }

                SettingsRow(
                    title: NSLocalizedString("识别语言", comment: "OCR recognition languages"),
                    subtitle: NSLocalizedString("未选择时使用系统语言", comment: "OCR languages hint")
                ) {
                    ocrLanguagesMenu
                }

                SettingsToggleRow(
                    title: NSLocalizedString("文字校正", comment: "OCR language correction"),
                    subtitle: NSLocalizedString("自动更正识别出的文字", comment: "OCR language correction subtitle"),
                    isOn: $ocrUsesLanguageCorrection
                )
                .onChange(of: ocrUsesLanguageCorrection) { _, newValue in
                    DeckUserDefaults.ocrUsesLanguageCorrection = newValue
                }

                SettingsRow(
                    title: NSLocalizedString("最大文本长度", comment: "OCR max text length"),
                    subtitle: NSLocalizedString("每张图片最多保存的字符数", comment: "OCR max text length subtitle")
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

                SettingsRow(
                    title: NSLocalizedString("历史图片", comment: "OCR of images that are already in the history"),
                    subtitle: NSLocalizedString("识别导入的图片和此前未识别的图片中的文字", comment: "OCR of images that are already in the history, subtitle"),
                    showDivider: false
                ) {
                    OCRBacklogControl()
                }
            }
        }
        .onAppear {
            launchAtLogin = LaunchAtLogin.isOn
            refreshPermissionStatus()
            startPermissionTimer()
        }
        .onDisappear {
            stopPermissionTimer()
        }
        .alert(NSLocalizedString("重新打开 Deck？", comment: "Restart required alert title"), isPresented: $showRestartAlert) {
            Button(NSLocalizedString("以后", comment: "Restart later")) { }
            Button(NSLocalizedString("重新打开", comment: "Restart now")) {
                restartApp()
            }
        } message: {
            Text(NSLocalizedString("新语言将在重新打开 Deck 后生效。", comment: "Restart required message"))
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
            MainWindowController.existing?.applyAppearancePreference()
        }
    }
    
    // MARK: - Accessibility Settings

    private var permissionSubtitle: String {
        switch pastePermission {
        case .granted: NSLocalizedString("Deck 可以直接粘贴到其他 App", comment: "Accessibility granted")
        case .limited: AccessibilityPermission.limitedTitle
        case .missing: NSLocalizedString("若要直接粘贴到其他 App，请允许 Deck", comment: "Accessibility not granted")
        }
    }

    private func refreshPermissionStatus() {
        pastePermission = .current
        isInputMonitoringMissing = InputMonitoringPermission.isMissing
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

/// Starts and stops the recognition of older images, and counts them. Its width does not change while it counts.
private struct OCRBacklogControl: View {
    @State private var backlog = OCRBacklog.shared

    var body: some View {
        HStack(spacing: 8) {
            if let progress = backlog.progress {
                ZStack(alignment: .trailing) {
                    Text(verbatim: "\(progress.total) / \(progress.total)").hidden()
                    Text(verbatim: "\(progress.done) / \(progress.total)")
                }
                .monospacedDigit()
                .font(.system(size: SettingsMetrics.titleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
                .fixedSize()
            }
            if backlog.isRunning {
                Button(NSLocalizedString("停止", comment: "Stop recognizing text in images")) { backlog.stop() }
                    .buttonStyle(SettingsButtonStyle())
            } else {
                Button(NSLocalizedString("识别", comment: "Recognize text in images")) { backlog.start() }
                    .buttonStyle(SettingsButtonStyle())
            }
        }
        .fixedSize()
    }
}
