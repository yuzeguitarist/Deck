// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Curated bidirectional canonical app-alias registry so bilingual queries
/// (e.g. `访达` ↔ `Finder`, `微信`/`wx` ↔ `WeChat`, `谷歌浏览器` ↔ `Google Chrome`)
/// and common shorthands (`vscode` ↔ `Visual Studio Code` / `Code`) work identically
/// regardless of macOS UI language, across faceted search, single-term lookup,
/// explicit `app:` rules, Hybrid search, and Security Mode.
nonisolated enum SearchAppAliases {
    private struct Group: Sendable {
        let queryAliases: [String]
        let appNames: [String]
        let highConfidenceCJKCompoundAliases: [String]
    }

    private static let groups: [Group] = [
        Group(
            queryAliases: ["finder", "访达"],
            appNames: ["finder", "访达"],
            highConfidenceCJKCompoundAliases: ["访达"]
        ),
        Group(
            queryAliases: ["wechat", "微信", "weixin", "wx"],
            appNames: ["wechat", "微信", "weixin"],
            highConfidenceCJKCompoundAliases: ["微信"]
        ),
        Group(
            queryAliases: ["vscode", "visual studio code", "visualstudiocode", "vs code"],
            appNames: [
                "visual studio code",
                "visualstudiocode",
                "vscode",
                "code",
                "visual studio code - insiders",
                "code - insiders"
            ],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["terminal", "终端"],
            appNames: ["terminal", "终端"],
            highConfidenceCJKCompoundAliases: ["终端"]
        ),
        Group(
            queryAliases: ["notes", "备忘录"],
            appNames: ["notes", "备忘录"],
            highConfidenceCJKCompoundAliases: ["备忘录"]
        ),
        Group(
            queryAliases: ["preview", "预览"],
            appNames: ["preview", "预览"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["messages", "信息"],
            appNames: ["messages", "信息"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["mail", "邮件"],
            appNames: ["mail", "邮件"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["calendar", "日历"],
            appNames: ["calendar", "日历"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["photos", "照片"],
            appNames: ["photos", "照片"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["music", "音乐"],
            appNames: ["music", "音乐"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["reminders", "提醒事项"],
            appNames: ["reminders", "提醒事项"],
            highConfidenceCJKCompoundAliases: ["提醒事项"]
        ),
        Group(
            queryAliases: ["shortcuts", "快捷指令"],
            appNames: ["shortcuts", "快捷指令"],
            highConfidenceCJKCompoundAliases: ["快捷指令"]
        ),
        Group(
            queryAliases: [
                "system settings", "systemsettings",
                "system preferences", "systempreferences",
                "系统设置", "系统偏好设置"
            ],
            appNames: [
                "system settings", "systemsettings",
                "system preferences", "systempreferences",
                "系统设置", "系统偏好设置"
            ],
            highConfidenceCJKCompoundAliases: ["系统偏好设置", "系统设置"]
        ),
        Group(
            queryAliases: ["google chrome", "googlechrome", "chrome", "谷歌浏览器"],
            appNames: ["google chrome", "googlechrome", "chrome", "谷歌浏览器"],
            highConfidenceCJKCompoundAliases: ["谷歌浏览器"]
        ),
        Group(
            queryAliases: ["lark", "feishu", "飞书"],
            appNames: ["lark", "feishu", "飞书"],
            highConfidenceCJKCompoundAliases: ["飞书"]
        ),
        Group(
            queryAliases: ["wecom", "wework", "企业微信", "企微"],
            appNames: ["wecom", "wework", "企业微信", "企微"],
            highConfidenceCJKCompoundAliases: ["企业微信", "企微"]
        ),
        Group(
            queryAliases: ["dingtalk", "钉钉"],
            appNames: ["dingtalk", "钉钉"],
            highConfidenceCJKCompoundAliases: ["钉钉"]
        ),
        Group(
            queryAliases: ["safari", "safari浏览器", "safari 浏览器"],
            appNames: ["safari", "safari浏览器", "safari 浏览器"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["textedit", "文本编辑"],
            appNames: ["textedit", "文本编辑"],
            highConfidenceCJKCompoundAliases: ["文本编辑"]
        ),
        Group(
            queryAliases: ["activity monitor", "activitymonitor", "活动监视器"],
            appNames: ["activity monitor", "activitymonitor", "活动监视器"],
            highConfidenceCJKCompoundAliases: ["活动监视器"]
        ),
        Group(
            queryAliases: ["calculator", "计算器"],
            appNames: ["calculator", "计算器"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["contacts", "通讯录"],
            appNames: ["contacts", "通讯录"],
            highConfidenceCJKCompoundAliases: ["通讯录"]
        ),
        Group(
            queryAliases: ["screenshot", "截屏"],
            appNames: ["screenshot", "截屏"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["maps", "地图"],
            appNames: ["maps", "地图"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["weather", "天气"],
            appNames: ["weather", "天气"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["clock", "时钟"],
            appNames: ["clock", "时钟"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["voice memos", "voicememos", "语音备忘录"],
            appNames: ["voice memos", "voicememos", "语音备忘录"],
            highConfidenceCJKCompoundAliases: ["语音备忘录"]
        ),
        Group(
            queryAliases: ["books", "图书"],
            appNames: ["books", "图书"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["podcasts", "播客"],
            appNames: ["podcasts", "播客"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["freeform", "无边记"],
            appNames: ["freeform", "无边记"],
            highConfidenceCJKCompoundAliases: ["无边记"]
        ),
        Group(
            queryAliases: ["keynote", "keynote讲演", "keynote 讲演"],
            appNames: ["keynote", "keynote讲演", "keynote 讲演"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["pages", "pages文稿", "pages 文稿"],
            appNames: ["pages", "pages文稿", "pages 文稿"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["numbers", "numbers表格", "numbers 表格"],
            appNames: ["numbers", "numbers表格", "numbers 表格"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["telegram", "电报"],
            appNames: ["telegram", "电报"],
            highConfidenceCJKCompoundAliases: []
        ),
        Group(
            queryAliases: ["qq", "腾讯qq"],
            appNames: ["qq", "腾讯qq"],
            highConfidenceCJKCompoundAliases: []
        )
    ]

    static let multiWordAliases: [[String]] = groups.flatMap(\.queryAliases)
        .filter { $0.contains(" ") }
        .map { $0.split(separator: " ").map(String.init) }

    private static let queryAliasIndex: [String: [Int]] = {
        var index: [String: [Int]] = [:]
        for (groupIdx, group) in groups.enumerated() {
            for alias in group.queryAliases {
                let normalized = normalize(alias)
                guard !normalized.isEmpty else { continue }
                appendUnique(groupIdx, to: normalized, in: &index)
                let compact = SearchQuery.removingSpaces(normalized)
                if compact != normalized && compact.count >= 2 {
                    appendUnique(groupIdx, to: compact, in: &index)
                }
            }
        }
        return index
    }()

    private static let appNameIndex: [String: [Int]] = {
        var index: [String: [Int]] = [:]
        for (groupIdx, group) in groups.enumerated() {
            for name in group.appNames {
                let normalized = normalize(name)
                guard !normalized.isEmpty else { continue }
                appendUnique(groupIdx, to: normalized, in: &index)
                let compact = SearchQuery.removingSpaces(normalized)
                if compact != normalized && compact.count >= 2 {
                    appendUnique(groupIdx, to: compact, in: &index)
                }
            }
        }
        return index
    }()

    /// High-confidence `>= 2`-char CJK app aliases safe for splitting unspaced CJK compound
    /// queries (e.g. `微信发票`, `访达截图`, `企业微信报销`), sorted longest-first.
    static let highConfidenceCJKCompoundAliases: [String] = {
        var seen: Set<String> = []
        var list: [String] = []
        for group in groups {
            for alias in group.highConfidenceCJKCompoundAliases where alias.count >= 2 {
                if seen.insert(alias).inserted {
                    list.append(alias)
                }
            }
        }
        list.sort { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs < rhs
        }
        return list
    }()

    private static let highConfidenceCJKCompoundAliasSet: Set<String> = Set(highConfidenceCJKCompoundAliases)

    static func isHighConfidenceCJKCompoundAlias(_ raw: String) -> Bool {
        highConfidenceCJKCompoundAliasSet.contains(normalize(raw))
    }

    static func groupIndices(forQuery raw: String) -> [Int] {
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return [] }
        if let direct = queryAliasIndex[normalized] {
            return direct
        }
        let compact = SearchQuery.removingSpaces(normalized)
        if compact != normalized, let compactHit = queryAliasIndex[compact] {
            return compactHit
        }
        return []
    }

    static func hasAlias(forQuery raw: String) -> Bool {
        !groupIndices(forQuery: raw).isEmpty
    }

    /// True when two query/rule tokens resolve to the same canonical app group
    /// (e.g. `wechat` ↔ `wx`, `finder` ↔ `访达`, `vscode` ↔ `visual studio code`).
    static func sharesGroup(_ lhs: String, _ rhs: String) -> Bool {
        let leftGroups = groupIndices(forQuery: lhs)
        guard !leftGroups.isEmpty else { return false }
        let rightGroups = groupIndices(forQuery: rhs)
        guard !rightGroups.isEmpty else { return false }
        return leftGroups.contains { rightGroups.contains($0) }
    }

    static func groupIndices(forAppName appName: String, bundleName: String) -> [Int] {
        var result: [Int] = []
        func collect(_ raw: String) {
            let normalized = normalize(raw)
            guard !normalized.isEmpty else { return }
            if let direct = appNameIndex[normalized] {
                for id in direct where !result.contains(id) {
                    result.append(id)
                }
            }
            let compact = SearchQuery.removingSpaces(normalized)
            if compact != normalized, let compactHit = appNameIndex[compact] {
                for id in compactHit where !result.contains(id) {
                    result.append(id)
                }
            }
        }
        if !appName.isEmpty { collect(appName) }
        if !bundleName.isEmpty, bundleName != appName { collect(bundleName) }
        return result
    }

    static func matches(query rawQuery: String, appName: String, bundleName: String) -> Bool {
        matches(queryGroups: groupIndices(forQuery: rawQuery), appName: appName, bundleName: bundleName)
    }

    static func matches(queryGroups: [Int], appName: String, bundleName: String) -> Bool {
        guard !queryGroups.isEmpty else { return false }
        let appGroups = groupIndices(forAppName: appName, bundleName: bundleName)
        guard !appGroups.isEmpty else { return false }
        for id in queryGroups where appGroups.contains(id) {
            return true
        }
        return false
    }

    /// Lowercased exact app-name / bundle-stem candidates belonging to the same canonical
    /// app group(s) as `rawQuery`. Callers MUST match these with exact equality
    /// (`LOWER(TRIM(app_name)) IN (...)`), never substring containment, so `vscode` -> `code`
    /// never falsely matches `Xcode`.
    static func expandedMatchNames(forQuery rawQuery: String) -> [String] {
        let matchedGroups = groupIndices(forQuery: rawQuery)
        guard !matchedGroups.isEmpty else { return [] }
        var seen: Set<String> = []
        var names: [String] = []
        for idx in matchedGroups {
            for name in groups[idx].appNames {
                let normalized = normalize(name)
                if !normalized.isEmpty, seen.insert(normalized).inserted {
                    names.append(normalized)
                }
            }
        }
        return names
    }

    private static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func appendUnique(_ value: Int, to key: String, in dict: inout [String: [Int]]) {
        if var existing = dict[key] {
            if !existing.contains(value) {
                existing.append(value)
                dict[key] = existing
            }
        } else {
            dict[key] = [value]
        }
    }
}
