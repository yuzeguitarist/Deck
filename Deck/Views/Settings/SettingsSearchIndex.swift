// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Settings search: static index plus match ranking.
// Entry titles match the titles of `SettingsRow` / `SettingsSection` in the pages,
// so they can be used directly as scroll anchors (see `settingsAnchor`).

import Foundation

struct SettingsSearchEntry: Identifiable, Hashable {
    let tab: SettingsTab
    let title: String
    let subtitle: String?
    /// AI settings entries exist only while their provider is selected; search must not silently change the user's provider.
    let aiProviders: Set<AIProviderType>?

    var id: String { tab.rawValue + "|" + title }

    init(_ tab: SettingsTab, _ title: String, _ subtitle: String? = nil, aiProviders: Set<AIProviderType>? = nil) {
        self.tab = tab
        self.title = title
        self.subtitle = subtitle
        self.aiProviders = aiProviders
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
            .init(.general, NSLocalizedString("开机自启动", comment: "Launch at login"),
                  NSLocalizedString("登录系统时自动启动 Deck", comment: "Launch at login subtitle")),
            .init(.general, NSLocalizedString("显示菜单栏图标", comment: "Show menu bar icon"),
                  NSLocalizedString("关闭后仍可通过快捷键呼出 Deck", comment: "Show menu bar icon subtitle")),
            .init(.general, NSLocalizedString("外观", comment: "Settings section: Appearance")),
            .init(.general, NSLocalizedString("主题", comment: "Theme")),
            .init(.general, NSLocalizedString("语言", comment: "Language")),
            .init(.general, NSLocalizedString("布局模式", comment: "Layout mode")),
            .init(.general, NSLocalizedString("竖版停靠", comment: "Vertical panel side")),
            .init(.general, NSLocalizedString("行为", comment: "Settings section: Behavior")),
            .init(.general, NSLocalizedString("复制时播放声音", comment: "Play sound on copy")),
            .init(.general, NSLocalizedString("双击直接粘贴", comment: "Double click to paste"),
                  NSLocalizedString("双击条目直接粘贴到当前应用", comment: "Double click to paste subtitle")),
            .init(.general, NSLocalizedString("打开面板时隐藏 Dock", comment: "Hide Dock when panel is active"),
                  NSLocalizedString("避免 Dock 随鼠标放大", comment: "Prevent Dock magnification under cursor")),
            .init(.general, NSLocalizedString("面板始终置顶", comment: "Keep panel above other apps"),
                  NSLocalizedString("关闭后，Yoink 这类悬浮工具可以显示在 Deck 上方", comment: "Allow other floating apps above Deck")),
            .init(.general, NSLocalizedString("删除确认", comment: "Delete confirmation"),
                  NSLocalizedString("删除记录时是否弹窗确认", comment: "Delete confirmation subtitle")),
            .init(.general, NSLocalizedString("氛围栏", comment: "Ambient bar toggle"),
                  NSLocalizedString("在底部展示 ASCII 动态艺术", comment: "Show ASCII art animation at the bottom")),
            .init(.general, NSLocalizedString("辅助功能权限", comment: "Settings section: Accessibility Permission")),
            .init(.general, NSLocalizedString("搜索", comment: "Settings section: Search")),
            .init(.general, NSLocalizedString("搜索模式", comment: "Search mode")),
            .init(.general, NSLocalizedString("智能功能", comment: "Settings section: Smart Features")),
            .init(.general, NSLocalizedString("自动净化链接追踪参数", comment: "Clean tracking params"),
                  NSLocalizedString("移除 utm_source、fbclid 等", comment: "Clean tracking params subtitle")),
            .init(.general, String(localized: "SmartLineBreakRemoval.title"),
                  String(localized: "SmartLineBreakRemoval.description")),
            .init(.general, String(localized: "SmartPurePaste.title"),
                  String(localized: "SmartPurePaste.description")),
            .init(.general, NSLocalizedString("即时数学计算", comment: "Instant calculation"),
                  NSLocalizedString("自动显示计算结果（如 128*24 = 3072）", comment: "Instant calculation subtitle")),
            .init(.general, NSLocalizedString("OCR 识别", comment: "Settings section: OCR")),
            .init(.general, NSLocalizedString("识别精度", comment: "OCR recognition level"),
                  NSLocalizedString("精度越高，速度越慢", comment: "OCR recognition level subtitle")),
            .init(.general, NSLocalizedString("文字校正", comment: "OCR language correction"),
                  NSLocalizedString("使用系统语言模型校正识别结果", comment: "OCR language correction subtitle")),
            .init(.general, NSLocalizedString("最大文本长度", comment: "OCR max text length"),
                  NSLocalizedString("限制 OCR 写入的字符数量", comment: "OCR max text length subtitle")),
            .init(.general, NSLocalizedString("识别语言", comment: "OCR recognition languages")),

            // keyboard
            .init(.keyboard, NSLocalizedString("全局快捷键", comment: "Settings section: Global Shortcuts")),
            .init(.keyboard, NSLocalizedString("显示/隐藏 Deck", comment: "Show/Hide Deck")),
            .init(.keyboard, NSLocalizedString("双击 Option 显示/隐藏", comment: "Double tap Option"),
                  NSLocalizedString("需要辅助功能权限", comment: "Requires accessibility permission")),
            .init(.keyboard, NSLocalizedString("双击 Command 显示/隐藏", comment: "Double tap Command"),
                  NSLocalizedString("需要辅助功能权限", comment: "Requires accessibility permission")),
            .init(.keyboard, NSLocalizedString("VIM 模式", comment: "Settings section: VIM Mode")),
            .init(.keyboard, NSLocalizedString("启用 Vim 风格导航", comment: "Enable Vim navigation"),
                  NSLocalizedString("为开发者设计的高效导航方式", comment: "Vim navigation subtitle")),
            .init(.keyboard, NSLocalizedString("默认进入插入模式", comment: "Vim: Start in insert mode"),
                  NSLocalizedString("打开面板后直接输入搜索，按 Esc 回到普通模式且保留输入", comment: "Vim insert mode description")),
            .init(.keyboard, NSLocalizedString("j/k 竖版导航方向", comment: "Vim vertical direction setting title"),
                  NSLocalizedString("仅影响竖版模式中的 j/k；横版继续按应用默认逻辑", comment: "Vim vertical direction setting subtitle")),
            .init(.keyboard, NSLocalizedString("模拟键盘输入粘贴", comment: "Typing paste setting title")),
            .init(.keyboard, NSLocalizedString("快捷键", comment: "Shortcut")),
            .init(.keyboard, NSLocalizedString("标准快捷键", comment: "Settings section: Standard Shortcuts")),
            .init(.keyboard, NSLocalizedString("主面板数字快贴修饰键", comment: "Main panel quick paste modifier title"),
                  NSLocalizedString("用于 Command + P 面板内 1-9 快速粘贴；队列模式下同样用于选择/取消", comment: "Main panel quick paste modifier subtitle")),
            .init(.keyboard, NSLocalizedString("队列模式", comment: "Settings section: Queue Mode")),
            .init(.keyboard, NSLocalizedString("数字映射起点", comment: "Queue mode quick select anchor title"),
                  NSLocalizedString("只影响队列模式下 1-9 的选择/取消逻辑", comment: "Queue mode quick select anchor subtitle")),
            .init(.keyboard, NSLocalizedString("依次粘贴快捷键", comment: "Queue paste shortcut title"),
                  NSLocalizedString("清空即关闭；关闭后可把 ⌘⇧V 设为显示/隐藏 Deck", comment: "Queue paste shortcut subtitle")),

            // privacy
            .init(.privacy, NSLocalizedString("隐私选项", comment: "Settings section: Privacy Options")),
            .init(.privacy, NSLocalizedString("允许在屏幕共享中显示", comment: "Allow display during screen sharing"),
                  NSLocalizedString("关闭后，在屏幕共享、录屏或演示时，窗口不会被捕获", comment: "Allow display during screen sharing subtitle")),
            .init(.privacy, NSLocalizedString("生成链接预览", comment: "Generate link preview"),
                  NSLocalizedString("开启后对链接生成预览，可能会影响一次性和敏感链接", comment: "Generate link preview subtitle")),
            .init(.privacy, NSLocalizedString("忽略机密内容", comment: "Ignore secret content"),
                  NSLocalizedString("检测到密码和敏感数据时不保存", comment: "Ignore secret content subtitle")),
            .init(.privacy, NSLocalizedString("智能窗口标题检测", comment: "Smart window title detection"),
                  NSLocalizedString("检测窗口标题包含「密码」「登录」等敏感关键词时不保存", comment: "Smart window title detection subtitle")),
            .init(.privacy, NSLocalizedString("银行卡号检测", comment: "Bank card detection"),
                  NSLocalizedString("检测到银行卡号时不保存（使用 Luhn 算法校验）", comment: "Bank card detection subtitle")),
            .init(.privacy, NSLocalizedString("证件号检测", comment: "Identity number detection"),
                  NSLocalizedString("检测身份证/护照/SSN 等证件号时不保存", comment: "Identity number detection subtitle")),
            .init(.privacy, NSLocalizedString("分析数据", comment: "Settings section: Analytics data")),
            .init(.privacy, NSLocalizedString("上传分析数据", comment: "Upload analytics data"),
                  NSLocalizedString("每天 15:00 自动上传分析数据（用于定位稳定性问题）", comment: "Auto upload analytics data daily at 3 PM")),
            .init(.privacy, NSLocalizedString("生物识别保护", comment: "Settings section: Biometric Protection")),
            .init(.privacy, NSLocalizedString("每次打开都需要验证", comment: "Require auth every time")),
            .init(.privacy, NSLocalizedString("安全状态", comment: "Settings section: Security Status")),
            .init(.privacy, NSLocalizedString("数据已加密保护", comment: "Data encrypted"),
                  NSLocalizedString("所有剪贴板历史已使用 AES-256 加密", comment: "AES-256 encryption")),
            .init(.privacy, NSLocalizedString("删除加密密钥", comment: "Delete encryption key"),
                  NSLocalizedString("这将解密所有数据", comment: "This will decrypt all data")),
            .init(.privacy, NSLocalizedString("隐写密钥", comment: "Settings section: Steganography key")),
            .init(.privacy, NSLocalizedString("共享口令", comment: "Shared passphrase")),

            // storage
            .init(.storage, NSLocalizedString("存储信息", comment: "Settings section: Storage Info")),
            .init(.storage, NSLocalizedString("存储位置", comment: "Storage location")),
            .init(.storage, NSLocalizedString("历史保留", comment: "Settings section: History Retention")),
            .init(.storage, NSLocalizedString("保留时长", comment: "Retention period")),
            .init(.storage, NSLocalizedString("整理与自检", comment: "Settings section: Maintenance")),
            .init(.storage, NSLocalizedString("一键整理", comment: "Run maintenance")),
            .init(.storage, NSLocalizedString("撤回上次整理", comment: "Undo maintenance")),
            .init(.storage, NSLocalizedString("使用自定义存储位置", comment: "Use custom storage location"),
                  NSLocalizedString("将数据存储到外置磁盘或云同步文件夹", comment: "Custom storage subtitle")),
            .init(.storage, NSLocalizedString("数据库自救备份", comment: "Settings section: Recovery backup")),
            .init(.storage, NSLocalizedString("自动维护恢复备份", comment: "Auto recovery backup"),
                  NSLocalizedString("用于数据库损坏时自救（非导出备份）", comment: "Recovery backup subtitle")),
            .init(.storage, NSLocalizedString("立即生成恢复备份", comment: "Create recovery backup now"),
                  NSLocalizedString("需要时可手动更新", comment: "Manual recovery backup subtitle")),
            .init(.storage, NSLocalizedString("立即从恢复备份还原数据库", comment: "Restore database from recovery backup now"),
                  NSLocalizedString("会用恢复备份覆盖当前数据库", comment: "Restore database from recovery backup subtitle")),
            .init(.storage, NSLocalizedString("数据管理", comment: "Settings section: Data Management")),
            .init(.storage, NSLocalizedString("导出剪贴板历史", comment: "Export clipboard history"),
                  NSLocalizedString("导出为备份文件", comment: "Export as backup")),
            .init(.storage, NSLocalizedString("导入剪贴板历史", comment: "Import clipboard history"),
                  NSLocalizedString("从备份文件恢复", comment: "Restore from backup")),
            .init(.storage, NSLocalizedString("清除所有数据", comment: "Clear all data"),
                  NSLocalizedString("删除全部剪贴板历史", comment: "Delete all clipboard history")),
            .init(.storage, NSLocalizedString("统计", comment: "Statistics title")),
            .init(.storage, NSLocalizedString("内容类型分布", comment: "Content type distribution")),
            .init(.storage, NSLocalizedString("常用应用", comment: "Top apps")),
            .init(.storage, NSLocalizedString("最近 7 天活动", comment: "Last 7 days activity")),

            // about
            .init(.about, NSLocalizedString("快捷键", comment: "About: Shortcuts")),
            .init(.about, NSLocalizedString("支持作者", comment: "About: Support author section")),
            .init(.about, NSLocalizedString("官网支持开发", comment: "About: Support on website title"),
                  NSLocalizedString("在官网查看定价与支持选项", comment: "About: Support on website subtitle")),
            .init(.about, NSLocalizedString("GitHub", comment: "About: GitHub repository link title"),
                  NSLocalizedString("在 GitHub 查看源码并加星", comment: "About: GitHub repository link subtitle")),
            .init(.about, NSLocalizedString("更新与反馈", comment: "About: Updates & Feedback")),
            .init(.about, NSLocalizedString("检查更新", comment: "About: Check for updates title"),
                  NSLocalizedString("每日 20:00 自动检查更新", comment: "About: Auto update schedule")),
            .init(.about, NSLocalizedString("问卷调查", comment: "About: Survey title"),
                  NSLocalizedString("花 1 分钟告诉我们您的使用体验，帮助我们改进服务质量", comment: "About: Survey subtitle")),
            .init(.about, NSLocalizedString("提交反馈", comment: "About: Submit feedback title")),

            // aiAssistant
            .init(.aiAssistant, NSLocalizedString("提供商", comment: "AI settings section: Providers")),
            .init(.aiAssistant, NSLocalizedString("配置项", comment: "AI settings section: Configuration")),
            .init(.aiAssistant, NSLocalizedString("账户状态", comment: "AI settings: account status"), aiProviders: [.chatgpt]),
            .init(.aiAssistant, NSLocalizedString("默认模型", comment: "AI settings: default model"),
                  NSLocalizedString("模型可用性取决于当前 ChatGPT 账户。也可手动输入模型 ID。", comment: "AI settings: ChatGPT model availability"), aiProviders: [.chatgpt]),
            .init(.aiAssistant, NSLocalizedString("API 接口地址", comment: "AI settings: API base URL"), aiProviders: [.openaiAPI, .anthropic]),
            .init(.aiAssistant, NSLocalizedString("API Token", comment: "AI settings: API token"), aiProviders: [.openaiAPI, .anthropic]),
            .init(.aiAssistant, NSLocalizedString("模型名称", comment: "AI settings: model name"), aiProviders: [.openaiAPI, .anthropic, .ollama]),
            .init(.aiAssistant, NSLocalizedString("本地客户端", comment: "AI settings: local client"), aiProviders: [.ollama]),
            .init(.aiAssistant, NSLocalizedString("本地 API 地址", comment: "AI settings: local API URL"), aiProviders: [.ollama]),
            .init(.aiAssistant, NSLocalizedString("API Token（可选）", comment: "AI settings: optional token"), aiProviders: [.ollama]),
            .init(.aiAssistant, NSLocalizedString("模型探测", comment: "AI settings: model discovery"), aiProviders: [.openaiAPI, .anthropic, .ollama]),
            .init(.aiAssistant, NSLocalizedString("快捷键", comment: "AI settings section: shortcut")),
            .init(.aiAssistant, NSLocalizedString("AI 聊天窗口", comment: "AI settings: chat window shortcut"),
                  NSLocalizedString("默认 Option + Shift + Space", comment: "AI settings: default shortcut hint")),
            .init(.aiAssistant, NSLocalizedString("记忆", comment: "AI settings section: memory")),
            .init(.aiAssistant, NSLocalizedString("跨窗口记忆", comment: "AI settings: cross-window memory title")),
            .init(.aiAssistant, NSLocalizedString("会话长上下文", comment: "AI settings section: session context")),
            .init(.aiAssistant, NSLocalizedString("加密长上下文", comment: "AI settings: session context toggle title")),

            // cursorAssistant
            .init(.cursorAssistant, NSLocalizedString("基本设置", comment: "Settings section: Basic Settings")),
            .init(.cursorAssistant, NSLocalizedString("启用光标助手", comment: "Enable Cursor Assistant"),
                  NSLocalizedString("快速敲击触发键三次唤起助手", comment: "Trigger by tapping key three times")),
            .init(.cursorAssistant, NSLocalizedString("触发键", comment: "Trigger key")),
            .init(.cursorAssistant, NSLocalizedString("自定义触发键", comment: "Custom trigger shortcut"),
                  NSLocalizedString("点一下后按组合键，例如 Command + K", comment: "Tap once then press a key combo")),
            .init(.cursorAssistant, NSLocalizedString("使用说明", comment: "Settings section: Usage Instructions")),
            .init(.cursorAssistant, NSLocalizedString("快捷键", comment: "Settings section: Shortcuts")),

            // contextAware
            .init(.contextAware, NSLocalizedString("功能设置", comment: "Feature Settings")),
            .init(.contextAware, NSLocalizedString("启用上下文感知", comment: "Enable Context Aware"),
                  NSLocalizedString("在 Xcode 中优先显示代码，在 Photoshop 中优先显示图片和颜色", comment: "Prioritize code in Xcode, images and colors in Photoshop")),

            // scriptPlugins
            .init(.scriptPlugins, NSLocalizedString("操作", comment: "Actions")),
            .init(.scriptPlugins, NSLocalizedString("打开脚本目录", comment: "Open scripts directory")),
            .init(.scriptPlugins, NSLocalizedString("刷新插件列表", comment: "Reload plugins"),
                  NSLocalizedString("重新扫描脚本目录", comment: "Rescan scripts directory")),
            .init(.scriptPlugins, NSLocalizedString("最大输入/输出长度", comment: "Max input/output length")),

            // cliBridge
            .init(.cliBridge, NSLocalizedString("服务设置", comment: "Deck CLI settings section")),
            .init(.cliBridge, NSLocalizedString("启用 Deck CLI", comment: "Enable Deck CLI"),
                  NSLocalizedString("允许 deckclip 命令行工具与 Deck 通信", comment: "Deck CLI toggle subtitle")),

            // lanSharing
            .init(.lanSharing, NSLocalizedString("共享设置", comment: "Sharing settings")),
            .init(.lanSharing, NSLocalizedString("启用局域网共享", comment: "Enable LAN sharing"),
                  NSLocalizedString("开启后可被附近的 Deck 设备发现", comment: "Can be discovered by nearby Deck devices")),

            // iosSync
            .init(.iosSync, NSLocalizedString("功能说明", comment: "")),
            .init(.iosSync, NSLocalizedString("服务状态", comment: "")),
            .init(.iosSync, NSLocalizedString("启用 iOS 同步服务", comment: ""),
                  NSLocalizedString("关闭后 iPhone 快捷指令将无法连接", comment: "")),
            .init(.iosSync, NSLocalizedString("配对码", comment: "")),
            .init(.iosSync, NSLocalizedString("快捷指令", comment: "")),
            .init(.iosSync, NSLocalizedString("故障排查", comment: "")),
            .init(.iosSync, NSLocalizedString("网络", comment: ""),
                  NSLocalizedString("iPhone 与 Mac 需在同一局域网；若 Mac IP 变化请重新显示二维码安装快捷指令。若端口均被占用，检查本机安全软件或释放 38191–38194。若上传提示「暂不支持多个文件同步」，请一次只复制单个文件。", comment: "iOS sync troubleshooting network")),
            .init(.iosSync, NSLocalizedString("无法导入快捷指令", comment: ""),
                  NSLocalizedString("iOS 不接受未签名文件。请用相机扫二维码在 Safari 中下载，或使用本页「保存已签名快捷指令」后用隔空投送；勿直接打开仓库里的范例文件。", comment: ""))
        ]
    }()

    private struct Prepared {
        let entry: SettingsSearchEntry
        let title: SearchText
        let subtitle: SearchText?
    }

    private static let prepared: [Prepared] = entries.map {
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
        let aiProvider = AIProviderType(rawValue: DeckUserDefaults.aiProviderType) ?? .openaiAPI

        var groups: [SettingsSearchGroup] = []
        for tab in SettingsTab.allCases {
            let pageScore = preparedTabNames[tab].map { $0.score(for: query, base: 110) } ?? 0
            let matches: [(SettingsSearchEntry, Int, Int)] = prepared.enumerated().compactMap { index, item in
                guard item.entry.tab == tab else { return nil }
                if let providers = item.entry.aiProviders, !providers.contains(aiProvider) { return nil }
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
