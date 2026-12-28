// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Settings search: static index plus match ranking.
// Entry titles match the titles of `SettingsRow` / `SettingsSection` in the pages,
// so they can be used directly as scroll anchors (see `settingsAnchor`).

import Foundation

struct SettingsSearchEntry: Identifiable, Hashable {
    let tab: SettingsTab
    let title: String
    let subtitle: String?

    var id: String { tab.rawValue + "|" + title }

    init(_ tab: SettingsTab, _ title: String, _ subtitle: String? = nil) {
        self.tab = tab
        self.title = title
        self.subtitle = subtitle
    }
}

struct SettingsSearchGroup: Identifiable {
    let tab: SettingsTab
    let entries: [SettingsSearchEntry]
    let score: Int

    var id: SettingsTab { tab }
}

enum SettingsSearchIndex {
    static let entries: [SettingsSearchEntry] = {
        [
            // general
            .init(.general, NSLocalizedString("启动", comment: "Settings section: Launch")),
            .init(.general, NSLocalizedString("登录时打开", comment: "Launch at login")),
            .init(.general, NSLocalizedString("在后台保持活跃", comment: "Setting that keeps macOS from slowing Deck down in the background"),
                  NSLocalizedString("避免 macOS 在后台减慢 Deck，及时保存复制的内容", comment: "Stay active in the background: explanation")),
            .init(.general, NSLocalizedString("在菜单栏中显示", comment: "Show menu bar icon")),
            .init(.general, NSLocalizedString("外观", comment: "Settings section: Appearance")),
            .init(.general, NSLocalizedString("主题", comment: "Theme")),
            .init(.general, NSLocalizedString("语言", comment: "Language")),
            .init(.general, NSLocalizedString("布局模式", comment: "Layout mode")),
            .init(.general, NSLocalizedString("竖版停靠", comment: "Vertical panel side")),
            .init(.general, NSLocalizedString("紧凑列表", comment: "Vertical panel: one line per item"),
                  NSLocalizedString("每条记录只显示一行", comment: "Vertical panel: one line per item, subtitle")),
            .init(.general, NSLocalizedString("行为", comment: "Settings section: Behavior")),
            .init(.general, NSLocalizedString("复制时播放声音", comment: "Play sound on copy")),
            .init(.general, NSLocalizedString("连按以粘贴", comment: "Double click to paste"),
                  NSLocalizedString("连按记录以粘贴到当前 App", comment: "Double click to paste subtitle")),
            .init(.general, NSLocalizedString("打开面板时隐藏 Dock", comment: "Hide Dock when panel is active")),
            .init(.general, NSLocalizedString("将面板保持在最前", comment: "Keep panel above other apps"),
                  NSLocalizedString("在其他 App 的浮动窗口上方显示面板", comment: "Allow other floating apps above Deck")),
            .init(.general, NSLocalizedString("删除前询问", comment: "Delete confirmation")),
            .init(.general, NSLocalizedString("氛围栏", comment: "Ambient bar toggle"),
                  NSLocalizedString("在面板底部显示 ASCII 动画", comment: "Show ASCII art animation at the bottom")),
            .init(.general, NSLocalizedString("权限", comment: "Settings section: permissions")),
            .init(.general, NSLocalizedString("疑难解答", comment: "Settings: link to the troubleshooting guide, below the permissions")),
            .init(.general, AccessibilityPermission.listName),
            .init(.general, NSLocalizedString("搜索", comment: "Settings section: Search")),
            .init(.general, NSLocalizedString("搜索模式", comment: "Search mode")),
            .init(.general, NSLocalizedString("智能功能", comment: "Settings section: Smart Features")),
            .init(.general, NSLocalizedString("移除链接跟踪", comment: "Clean tracking params"),
                  NSLocalizedString("移除链接中的 utm_source 和 fbclid 等参数", comment: "Clean tracking params subtitle")),
            .init(.general, String(localized: "SmartLineBreakRemoval.title"),
                  String(localized: "SmartLineBreakRemoval.description")),
            .init(.general, String(localized: "SmartPurePaste.title"),
                  String(localized: "SmartPurePaste.description")),
            .init(.general, NSLocalizedString("即时计算", comment: "Instant calculation"),
                  NSLocalizedString("显示算式的结果，例如 128*24 = 3072", comment: "Instant calculation subtitle")),
            .init(.general, NSLocalizedString("文字识别", comment: "Settings section: OCR")),
            .init(.general, NSLocalizedString("识别精度", comment: "OCR recognition level"),
                  NSLocalizedString("精度越高，识别速度越慢", comment: "OCR recognition level subtitle")),
            .init(.general, NSLocalizedString("文字校正", comment: "OCR language correction"),
                  NSLocalizedString("自动更正识别出的文字", comment: "OCR language correction subtitle")),
            .init(.general, NSLocalizedString("最大文本长度", comment: "OCR max text length"),
                  NSLocalizedString("每张图片最多保存的字符数", comment: "OCR max text length subtitle")),
            .init(.general, NSLocalizedString("识别语言", comment: "OCR recognition languages")),
            .init(.general, NSLocalizedString("历史图片", comment: "OCR of images that are already in the history"),
                  NSLocalizedString("识别导入的图片和此前未识别的图片中的文字", comment: "OCR of images that are already in the history, subtitle")),

            // keyboard
            .init(.keyboard, NSLocalizedString("保持面板打开", comment: "Keep the panel open while other apps are used")),
            .init(.keyboard, NSLocalizedString("扩大选择", comment: "Shortcuts: extend the selection to more items")),
            .init(.keyboard, NSLocalizedString("编辑文本", comment: "Shortcuts: edit the text of an item")),
            .init(.keyboard, NSLocalizedString("全局快捷键", comment: "Settings section: Global Shortcuts")),
            .init(.keyboard, NSLocalizedString("显示/隐藏 Deck", comment: "Show/Hide Deck")),
            .init(.keyboard, NSLocalizedString("连按两下 Option 键", comment: "Double tap Option")),
            .init(.keyboard, NSLocalizedString("连按两下 Command 键", comment: "Double tap Command")),
            .init(.keyboard, NSLocalizedString("在面板中", comment: "Settings section: keys that work in the panel")),
            .init(.keyboard, NSLocalizedString("快速粘贴修饰键", comment: "Main panel quick paste modifier title")),
            .init(.keyboard, NSLocalizedString("以键入方式粘贴", comment: "Typing paste setting title")),
            .init(.keyboard, NSLocalizedString("队列模式", comment: "Settings section: Queue Mode")),
            .init(.keyboard, NSLocalizedString("粘贴栈", comment: "Paste Stack shortcut title"),
                  NSLocalizedString("边复制边收集，按顺序粘贴", comment: "Paste Stack shortcut subtitle")),
            .init(.keyboard, NSLocalizedString("打开粘贴栈时使用 ⌘V 粘贴", comment: "Use Cmd+V while Paste Stack is open"),
                  NSLocalizedString("按 ⌥⇧⌘V 以纯文本粘贴。关闭后，改用下方的「按顺序粘贴」快捷键。", comment: "Use Cmd+V while Paste Stack is open subtitle")),
            .init(.keyboard, NSLocalizedString("编号起点", comment: "Queue mode quick select anchor title")),
            .init(.keyboard, NSLocalizedString("按顺序粘贴", comment: "Queue paste shortcut title"),
                  NSLocalizedString("若要停用，请清除快捷键", comment: "Queue paste shortcut subtitle")),
            .init(.keyboard, NSLocalizedString("Vim 模式", comment: "Settings section: Vim Mode")),
            .init(.keyboard, NSLocalizedString("启用 Vim 风格导航", comment: "Enable Vim navigation"),
                  NSLocalizedString("使用 H、J、K 和 L 键浏览面板", comment: "Vim navigation subtitle")),
            .init(.keyboard, NSLocalizedString("默认进入插入模式", comment: "Vim: Start in insert mode"),
                  NSLocalizedString("打开面板后即可输入以搜索。按 Esc 键返回普通模式。", comment: "Vim insert mode description")),
            .init(.keyboard, NSLocalizedString("j/k 竖版导航方向", comment: "Vim vertical direction setting title"),
                  NSLocalizedString("仅适用于竖版布局", comment: "Vim vertical direction setting subtitle")),

            // privacy
            .init(.privacy, NSLocalizedString("隐私选项", comment: "Settings section: Privacy Options")),
            .init(.privacy, NSLocalizedString("允许在屏幕共享中显示", comment: "Allow display during screen sharing"),
                  NSLocalizedString("在屏幕共享、录屏和演示时显示 Deck", comment: "Allow display during screen sharing subtitle")),
            .init(.privacy, NSLocalizedString("显示链接预览", comment: "Generate link preview"),
                  NSLocalizedString("Deck 会打开复制的链接以获取预览。一次性链接可能因此失效。", comment: "Generate link preview subtitle")),
            .init(.privacy, NSLocalizedString("忽略机密内容", comment: "Ignore secret content"),
                  NSLocalizedString("不保存密码和其他机密内容", comment: "Ignore secret content subtitle")),
            .init(.privacy, NSLocalizedString("忽略敏感窗口", comment: "Smart window title detection"),
                  NSLocalizedString("不保存从标题包含“密码”或“登录”等字词的窗口复制的内容", comment: "Smart window title detection subtitle")),
            .init(.privacy, NSLocalizedString("忽略银行卡号", comment: "Bank card detection")),
            .init(.privacy, NSLocalizedString("忽略证件号码", comment: "Identity number detection"),
                  NSLocalizedString("不保存包含身份证或护照等证件号码的内容", comment: "Identity number detection subtitle")),
            .init(.privacy, NSLocalizedString("忽略的 App", comment: "Settings section: Ignored Apps"),
                  NSLocalizedString("不保存从这些 App 复制的内容。", comment: "Don't save content copied from these apps.")),
            .init(.privacy, NSLocalizedString("生物识别保护", comment: "Settings section: Biometric Protection")),
            .init(.privacy, NSLocalizedString("每次打开都需要验证", comment: "Require auth every time")),
            .init(.privacy, NSLocalizedString("剪贴板历史已加密", comment: "Data encrypted"),
                  NSLocalizedString("使用 AES-256 加密", comment: "AES-256 encryption")),
            .init(.privacy, NSLocalizedString("删除加密密钥", comment: "Delete encryption key"),
                  NSLocalizedString("解密剪贴板历史，并移除密钥", comment: "This will decrypt all data")),
            .init(.privacy, NSLocalizedString("隐写密钥", comment: "Settings section: Steganography key")),
            .init(.privacy, NSLocalizedString("共享口令", comment: "Shared passphrase")),
            .init(.privacy, NSLocalizedString("分析数据", comment: "Settings section: Analytics data")),
            .init(.privacy, NSLocalizedString("共享分析数据", comment: "Upload analytics data"),
                  NSLocalizedString("每天自动发送分析数据，帮助改进 Deck 的稳定性", comment: "Auto upload analytics data daily at 3 PM")),

            // storage
            .init(.storage, NSLocalizedString("存储信息", comment: "Settings section: Storage Info")),
            .init(.storage, NSLocalizedString("剪贴板记录", comment: "Clipboard items")),
            .init(.storage, NSLocalizedString("已用空间", comment: "Storage used")),
            .init(.storage, NSLocalizedString("统计", comment: "Statistics title"),
                  NSLocalizedString("复制数量、内容类型和常用 App", comment: "Storage: what the statistics page shows")),
            .init(.storage, NSLocalizedString("历史记录", comment: "Settings section: History Retention")),
            .init(.storage, NSLocalizedString("保留时间", comment: "Retention period")),
            .init(.storage, NSLocalizedString("维护", comment: "Settings section: Maintenance")),
            .init(.storage, NSLocalizedString("优化存储空间", comment: "Run maintenance"),
                  NSLocalizedString("移除过期和无效的记录", comment: "Maintenance summary")),
            .init(.storage, NSLocalizedString("使用自定义存储位置", comment: "Use custom storage location"),
                  NSLocalizedString("使用外置磁盘或云同步文件夹", comment: "Custom storage subtitle")),
            .init(.storage, NSLocalizedString("恢复备份", comment: "Settings section: Recovery backup")),
            .init(.storage, NSLocalizedString("自动备份", comment: "Auto recovery backup"),
                  NSLocalizedString("如果数据库损坏，你可以从备份恢复", comment: "Recovery backup subtitle")),
            .init(.storage, NSLocalizedString("更新备份", comment: "Create recovery backup now"),
                  NSLocalizedString("备份当前数据库", comment: "Manual recovery backup subtitle")),
            .init(.storage, NSLocalizedString("从备份恢复", comment: "Restore database from recovery backup now"),
                  NSLocalizedString("将当前数据库替换为备份", comment: "Restore database from recovery backup subtitle")),
            .init(.storage, NSLocalizedString("数据管理", comment: "Settings section: Data Management")),
            .init(.storage, NSLocalizedString("导出剪贴板历史", comment: "Export clipboard history"),
                  NSLocalizedString("导出为备份文件", comment: "Export as backup")),
            .init(.storage, NSLocalizedString("导入剪贴板历史", comment: "Import clipboard history"),
                  NSLocalizedString("从备份文件恢复", comment: "Restore from backup")),
            .init(.storage, NSLocalizedString("从其他 App 导入", comment: "Import the history of other clipboard apps"),
                  ClipboardMigration.shared.sourceNames),
            .init(.storage, NSLocalizedString("清除所有数据", comment: "Clear all data"),
                  NSLocalizedString("删除全部剪贴板历史", comment: "Delete all clipboard history")),

            // about
            .init(.about, NSLocalizedString("更新与反馈", comment: "About: Updates & Feedback")),
            .init(.about, NSLocalizedString("检查更新", comment: "About: Check for updates title"),
                  NSLocalizedString("每天自动检查更新", comment: "About: Auto update schedule")),
            .init(.about, NSLocalizedString("问卷调查", comment: "About: Survey title")),
            .init(.about, NSLocalizedString("提交反馈", comment: "About: Submit feedback title")),
            .init(.about, NSLocalizedString("支持作者", comment: "About: Support author section")),
            .init(.about, NSLocalizedString("支持 Deck", comment: "About: Support on website title")),
            .init(.about, NSLocalizedString("GitHub", comment: "About: GitHub repository link title")),

            // aiAssistant
            .init(.aiAssistant, NSLocalizedString("账户", comment: "AI settings section: accounts"),
                  "Claude ChatGPT Cursor Gemini OpenRouter Anthropic OpenAI compatible 兼容 Ollama LM Studio"),
            .init(.aiAssistant, NSLocalizedString("默认模型", comment: "AI settings section: default models")),
            .init(.aiAssistant, NSLocalizedString("对话", comment: "AI settings: chat model"),
                  NSLocalizedString("用于聊天窗口和命令行", comment: "AI settings: chat model subtitle")),
            .init(.aiAssistant, NSLocalizedString("智能规则", comment: "Settings tab: Smart Rules"),
                  NSLocalizedString("用于智能规则中的 AI 动作", comment: "AI settings: rules model subtitle")),
            .init(.aiAssistant, NSLocalizedString("操作权限", comment: "AI settings: what the AI may do without asking"),
                  NSLocalizedString("仅在操作无法撤销时询问", comment: "AI permission mode: what automatic means")),
            .init(.aiAssistant, NSLocalizedString("AI 聊天窗口", comment: "AI settings: chat window shortcut"),
                  NSLocalizedString("默认快捷键为 ⌥⇧Space", comment: "AI settings: default shortcut hint")),
            .init(.aiAssistant, NSLocalizedString("记忆", comment: "AI settings section: memory")),
            .init(.aiAssistant, NSLocalizedString("启用记忆", comment: "AI settings: cross-window memory title")),
            .init(.aiAssistant, NSLocalizedString("工作笔记", comment: "AI settings section: session context")),
            .init(.aiAssistant, NSLocalizedString("启用工作笔记", comment: "AI settings: session context toggle title")),

            // smartRules
            .init(.smartRules, NSLocalizedString("规则", comment: "Smart rules: list section")),

            // templateLibrary
            .init(.templateLibrary, NSLocalizedString("模版库", comment: "Template Library")),

            // cursorAssistant
            .init(.cursorAssistant, NSLocalizedString("基本设置", comment: "Settings section: Basic Settings")),
            .init(.cursorAssistant, NSLocalizedString("启用光标助手", comment: "Enable Cursor Assistant")),
            .init(.cursorAssistant, NSLocalizedString("触发键", comment: "Trigger key")),
            .init(.cursorAssistant, NSLocalizedString("自定义触发键", comment: "Custom trigger shortcut"),
                  NSLocalizedString("点按，然后按下组合键，例如 ⌘K", comment: "Tap once then press a key combo")),
            .init(.cursorAssistant, NSLocalizedString("触发词", comment: "Trigger word")),
            .init(.cursorAssistant, NSLocalizedString("内置触发词", comment: "Settings section: Built-in Triggers")),

            // contextAware
            .init(.contextAware, NSLocalizedString("启用上下文感知", comment: "Enable Context Aware")),
            .init(.contextAware, NSLocalizedString("App 偏好", comment: "App Preferences")),

            // scriptPlugins
            .init(.scriptPlugins, NSLocalizedString("已安装插件", comment: "Installed plugins")),
            .init(.scriptPlugins, NSLocalizedString("浏览插件商店", comment: "Script plugins: browse the store")),
            .init(.scriptPlugins, NSLocalizedString("打开插件文件夹", comment: "Open scripts directory")),
            .init(.scriptPlugins, NSLocalizedString("创建脚本插件", comment: "Creating script plugins")),
            .init(.scriptPlugins, NSLocalizedString("运行时限", comment: "Execution timeout")),
            .init(.scriptPlugins, NSLocalizedString("文本长度上限", comment: "Max input/output length")),

            // cliBridge
            .init(.cliBridge, NSLocalizedString("启用 Deck CLI", comment: "Enable Deck CLI")),
            .init(.cliBridge, NSLocalizedString("常用命令", comment: "Deck CLI quick start title")),

            // cloudSync
            .init(.cloudSync, NSLocalizedString("与附近的设备同步", comment: "Nearby sync: switch"),
                  NSLocalizedString("使用局域网和蓝牙，无需互联网", comment: "Nearby sync: how it works")),
            .init(.cloudSync, NSLocalizedString("添加设备", comment: "Nearby sync: add a device"),
                  NSLocalizedString("在另一台设备上打开 Deck，扫描二维码或粘贴配对链接", comment: "Nearby sync: how to add a device")),
            .init(.cloudSync, NSLocalizedString("iPhone 和 iPad 版 Deck", comment: "The Deck app for iPhone and iPad"),
                  NSLocalizedString("在所有设备上使用剪贴板历史", comment: "Deck for iPhone and iPad: what it is good for")),
            .init(.cloudSync, NSLocalizedString("设备", comment: "LAN sharing: devices section")),
            .init(.cloudSync, NSLocalizedString("在 iPhone 上使用 Deck AI", comment: "AI on iPhone: switch")),

            // lanSharing
            .init(.lanSharing, NSLocalizedString("共享设置", comment: "Sharing settings")),
            .init(.lanSharing, NSLocalizedString("启用局域网共享", comment: "Enable LAN sharing")),
            .init(.lanSharing, NSLocalizedString("设备名称", comment: "Device name")),
            .init(.lanSharing, NSLocalizedString("设备", comment: "LAN sharing: devices section")),
            .init(.lanSharing, NSLocalizedString("手动添加设备", comment: "Manual add device")),
            .init(.lanSharing, NSLocalizedString("此 Mac", comment: "Local network"))
        ]
    }()

    private struct Prepared {
        let entry: SettingsSearchEntry
        let title: SearchText
        let subtitle: SearchText?
    }

    /// The row for iCloud is only in builds that may use it.
    private static let iCloud = SettingsSearchEntry(
        .cloudSync, NSLocalizedString("iCloud 同步", comment: "iCloud sync"),
        NSLocalizedString("在你的设备之间同步剪贴板历史和标签", comment: "iCloud sync: what it does"))

    private static let guides = SettingsTab.allCases.flatMap { tab in
        tab.guides.map { SettingsSearchEntry(tab, $0.title) }
    }

    private static let shown = entries + guides + (CloudSyncService.usesICloud ? [iCloud] : [])

    private static let prepared: [Prepared] = shown.map {
        Prepared(entry: $0, title: SearchText($0.title), subtitle: $0.subtitle.map(SearchText.init))
    }

    private static let preparedTabNames: [SettingsTab: SearchText] = Dictionary(
        uniqueKeysWithValues: SettingsTab.allCases.map { ($0, SearchText($0.displayName)) }
    )

    /// Maximum entries shown per page
    static let maxEntriesPerGroup = 12

    static func search(_ rawQuery: String) -> [SettingsSearchGroup] {
        let query = SearchText.normalize(rawQuery)
        guard !query.isEmpty else { return [] }

        var groups: [SettingsSearchGroup] = []
        for tab in SettingsTab.allCases {
            let pageScore = preparedTabNames[tab].map { $0.score(for: query, base: 110) } ?? 0
            let matches: [(SettingsSearchEntry, Int, Int)] = prepared.enumerated().compactMap { index, item in
                guard item.entry.tab == tab else { return nil }
                let score = max(item.title.score(for: query, base: 100), item.subtitle?.score(for: query, base: 40) ?? 0)
                return score > 0 ? (item.entry, score, index) : nil
            }
            guard pageScore > 0 || !matches.isEmpty else { continue }

            let sorted = matches
                .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
                .prefix(maxEntriesPerGroup)
                .map(\.0)
            let best = max(pageScore, matches.map(\.1).max() ?? 0)
            groups.append(SettingsSearchGroup(tab: tab, entries: Array(sorted), score: best))
        }

        let order = SettingsTab.allCases
        return groups.sorted {
            $0.score != $1.score
                ? $0.score > $1.score
                : (order.firstIndex(of: $0.tab) ?? 0) < (order.firstIndex(of: $1.tab) ?? 0)
        }
    }

    /// Range in the title that directly matches the query (for highlighting); pinyin matches are not highlighted.
    static func highlightRange(in text: String, query rawQuery: String) -> Range<String.Index>? {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        return text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive])
    }
}

/// Preprocessed searchable text: original, full pinyin, pinyin initials.
nonisolated private struct SearchText {
    let normalized: String
    let pinyin: String?
    let initials: String?

    init(_ text: String) {
        normalized = SearchText.normalize(text)
        if text.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            let mutable = NSMutableString(string: text) as CFMutableString
            CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false)
            CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
            let syllables = (mutable as String).lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
            pinyin = syllables.joined()
            initials = String(syllables.compactMap(\.first))
        } else {
            pinyin = nil
            initials = nil
        }
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func score(for query: String, base: Int) -> Int {
        if normalized.hasPrefix(query) { return base }
        if normalized.contains(query) { return base - 10 }

        // Pinyin matching applies only to pure-letter queries (full pinyin or initials of a Chinese title)
        let compact = query.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 2, compact.allSatisfy({ $0.isASCII && $0.isLetter }) else { return 0 }
        if let initials, initials.hasPrefix(compact) { return base - 25 }
        if let pinyin, pinyin.hasPrefix(compact) { return base - 30 }
        if let pinyin, pinyin.contains(compact) { return base - 45 }
        return 0
    }
}
