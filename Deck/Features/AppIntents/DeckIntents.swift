// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents
import AppKit
import UniformTypeIdentifiers

struct ClipboardItemEntity: AppEntity {
    nonisolated static let typeDisplayRepresentation: TypeDisplayRepresentation = "剪贴板项目"
    nonisolated static let defaultQuery = ClipboardItemQuery()
    
    var id: String  // Use String instead of Int64 for EntityIdentifierConvertible
    var itemId: Int64
    var content: String
    var customTitle: String?
    var type: String
    var appName: String
    var timestamp: Date
    
    var displayRepresentation: DisplayRepresentation {
        let title = customTitle ?? String(content.prefix(50))
        let subtitle = "\(appName) · \(type)"
        return DisplayRepresentation(title: LocalizedStringResource(stringLiteral: title),
                                    subtitle: LocalizedStringResource(stringLiteral: subtitle))
    }
    
    @MainActor
    init(from item: ClipboardItem) {
        let itemId = item.id ?? 0
        self.id = String(itemId)
        self.itemId = itemId
        self.content = item.searchText
        self.customTitle = item.displayTitle
        self.type = item.itemType.displayName
        self.appName = item.appName
        self.timestamp = Date(timeIntervalSince1970: TimeInterval(item.timestamp))
    }
}

struct ClipboardItemQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ClipboardItemEntity] {
        let ids = identifiers.compactMap { Int64($0) }
        let items = await DeckDataStore.shared.fetchItems(ids: ids)
        return await MainActor.run {
            items.map { ClipboardItemEntity(from: $0) }
        }
    }
    
    func suggestedEntities() async throws -> [ClipboardItemEntity] {
        let items = await DeckDataStore.shared.fetchRecent(count: 10)
        return await MainActor.run {
            items.map { ClipboardItemEntity(from: $0) }
        }
    }
}

struct GetRecentClipboardItems: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取最近的剪贴板记录"
    nonisolated static let description = IntentDescription("获取最近复制的内容")
    
    @Parameter(title: "数量", default: 5)
    var count: Int
    
    @Parameter(title: "类型")
    var itemType: ClipboardTypeOption?
    
    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("获取最近 \(\.$count) 条 \(\.$itemType) 记录")
    }
    
    func perform() async throws -> some ReturnsValue<[ClipboardItemEntity]> {
        let typeFilter = itemType?.toItemTypes()
        let items = await DeckDataStore.shared.fetchRecent(count: count, typeFilter: typeFilter)
        let entities = await MainActor.run {
            items.map { ClipboardItemEntity(from: $0) }
        }
        return .result(value: entities)
    }
}

struct GetRecentText: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取最近的文本"
    nonisolated static let description = IntentDescription("获取最近复制的文本内容")
    
    @Parameter(title: "数量", default: 1)
    var count: Int
    
    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("获取最近 \(\.$count) 条文本")
    }
    
    func perform() async throws -> some ReturnsValue<[String]> {
        let items = await DeckDataStore.shared.fetchRecent(count: count, typeFilter: ["text", "code"])
        let texts = await MainActor.run {
            items.map { $0.searchText }
        }
        return .result(value: texts)
    }
}

struct GetRecentURLs: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取最近的链接"
    nonisolated static let description = IntentDescription("获取最近复制的 URL 链接")
    
    @Parameter(title: "数量", default: 5)
    var count: Int
    
    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("获取最近 \(\.$count) 条链接")
    }
    
    func perform() async throws -> some ReturnsValue<[String]> {
        let items = await DeckDataStore.shared.fetchRecent(count: count, typeFilter: ["url"])
        let urls = await MainActor.run {
            items.compactMap { item -> String? in
                if let urlString = String(data: item.data, encoding: .utf8) {
                    return urlString
                }
                return item.searchText
            }
        }
        return .result(value: urls)
    }
}

struct GetRecentImage: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取最近的图片"
    nonisolated static let description = IntentDescription("获取最近复制的图片")
    
    @MainActor
    func perform() async throws -> some ReturnsValue<IntentFile?> {
        let items = await DeckDataStore.shared.fetchRecent(count: 1, typeFilter: ["image"])
        guard let item = items.first else {
            return .result(value: nil)
        }
        
        let imageData = item.resolvedData() ?? item.data
        let file = IntentFile(data: imageData, filename: "clipboard_image.png", type: UTType.png)
        return .result(value: file)
    }
}

struct SearchClipboard: AppIntent {
    nonisolated static let title: LocalizedStringResource = "搜索剪贴板历史"
    nonisolated static let description = IntentDescription("通过关键词搜索剪贴板历史记录")
    
    @Parameter(title: "关键词")
    var keyword: String
    
    @Parameter(title: "数量", default: 10)
    var count: Int
    
    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("搜索包含 \(\.$keyword) 的记录，最多 \(\.$count) 条")
    }
    
    func perform() async throws -> some ReturnsValue<[ClipboardItemEntity]> {
        let items = await DeckDataStore.shared.searchItems(keyword: keyword, limit: count)
        let entities = await MainActor.run {
            items.map { ClipboardItemEntity(from: $0) }
        }
        return .result(value: entities)
    }
}

struct CopyToClipboard: AppIntent {
    nonisolated static let title: LocalizedStringResource = "复制到剪贴板"
    nonisolated static let description = IntentDescription("将文本复制到系统剪贴板")
    
    @Parameter(title: "文本")
    var text: String
    
    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("复制 \(\.$text) 到剪贴板")
    }
    
    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        return .result()
    }
}

struct ClearClipboardHistory: AppIntent {
    nonisolated static let title: LocalizedStringResource = "清空剪贴板历史"
    nonisolated static let description = IntentDescription("清空所有剪贴板历史记录（需要确认）")
    
    @Parameter(title: "确认清空", default: false)
    var confirm: Bool
    
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard confirm else {
            return .result(value: "请将「确认清空」设为 true 以执行清空操作")
        }
        
        await DeckDataStore.shared.clearAll()
        return .result(value: "已清空所有剪贴板历史")
    }
}

struct GetClipboardCount: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取剪贴板数量"
    nonisolated static let description = IntentDescription("获取当前保存的剪贴板记录数量")
    
    @Parameter(title: "类型")
    var itemType: ClipboardTypeOption?
    
    func perform() async throws -> some ReturnsValue<Int> {
        let count = await DeckDataStore.shared.getCount(typeFilter: itemType?.toItemTypes())
        return .result(value: count)
    }
}

enum ClipboardTypeOption: String, AppEnum {
    case all = "all"
    case text = "text"
    case image = "image"
    case file = "file"
    case url = "url"
    case code = "code"
    case color = "color"
    
    nonisolated static let typeDisplayRepresentation: TypeDisplayRepresentation = "剪贴板类型"
    
    nonisolated static let caseDisplayRepresentations: [ClipboardTypeOption: DisplayRepresentation] = [
        .all: "全部",
        .text: "文本",
        .image: "图片",
        .file: "文件",
        .url: "链接",
        .code: "代码",
        .color: "颜色"
    ]
    
    func toItemTypes() -> [String]? {
        switch self {
        case .all: return nil
        case .text: return ["text"]
        case .image: return ["image"]
        case .file: return ["file"]
        case .url: return ["url"]
        case .code: return ["code"]
        case .color: return ["color"]
        }
    }
}

struct TagEntity: AppEntity {
    nonisolated static let typeDisplayRepresentation: TypeDisplayRepresentation = "标签"
    nonisolated static let defaultQuery = TagQuery()

    var id: String
    var tagId: Int
    var name: String
    var isSystem: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name))
    }

    init(from tag: DeckTag) {
        self.id = String(tag.id)
        self.tagId = tag.id
        self.name = tag.name
        self.isSystem = tag.isSystem
    }
}

struct TagQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [TagEntity] {
        let ids = Set(identifiers.compactMap { Int($0) })
        let allTags = await MainActor.run { DeckTag.systemTags + DeckUserDefaults.userTags }
        return allTags.filter { ids.contains($0.id) }.map { TagEntity(from: $0) }
    }

    func suggestedEntities() async throws -> [TagEntity] {
        let allTags = await MainActor.run { DeckTag.systemTags + DeckUserDefaults.userTags }
        return allTags.map { TagEntity(from: $0) }
    }
}

struct SetItemTag: AppIntent {
    nonisolated static let title: LocalizedStringResource = "设置标签"
    nonisolated static let description = IntentDescription("为剪贴板项目设置标签")

    @Parameter(title: "剪贴板项目")
    var item: ClipboardItemEntity

    @Parameter(title: "标签")
    var tag: TagEntity

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("将 \(\.$item) 设置为 \(\.$tag)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        await DeckDataStore.shared.updateItemTagById(id: item.itemId, tagId: tag.tagId)
        return .result(value: "已将项目标记为「\(tag.name)」")
    }
}

struct RemoveItemTag: AppIntent {
    nonisolated static let title: LocalizedStringResource = "移除标签"
    nonisolated static let description = IntentDescription("移除剪贴板项目的标签")

    @Parameter(title: "剪贴板项目")
    var item: ClipboardItemEntity

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("移除 \(\.$item) 的标签")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        await DeckDataStore.shared.updateItemTagById(id: item.itemId, tagId: -1)
        return .result(value: "已移除标签")
    }
}

struct GetClipboardByApp: AppIntent {
    nonisolated static let title: LocalizedStringResource = "按应用获取剪贴板"
    nonisolated static let description = IntentDescription("获取来自特定应用的剪贴板记录")

    @Parameter(title: "应用名称")
    var appName: String

    @Parameter(title: "数量", default: 10)
    var count: Int

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("获取来自 \(\.$appName) 的最近 \(\.$count) 条记录")
    }

    func perform() async throws -> some ReturnsValue<[ClipboardItemEntity]> {
        let items = await DeckDataStore.shared.fetchByApp(appName: appName, limit: count)
        let entities = await MainActor.run {
            items.map { ClipboardItemEntity(from: $0) }
        }
        return .result(value: entities)
    }
}

enum MonitoringAction: String, AppEnum {
    case pause = "pause"
    case resume = "resume"
    case pauseFor = "pauseFor"

    nonisolated static let typeDisplayRepresentation: TypeDisplayRepresentation = "监控操作"

    nonisolated static let caseDisplayRepresentations: [MonitoringAction: DisplayRepresentation] = [
        .pause: "暂停",
        .resume: "恢复",
        .pauseFor: "定时暂停"
    ]
}

struct ToggleClipboardMonitoring: AppIntent {
    nonisolated static let title: LocalizedStringResource = "控制剪贴板监控"
    nonisolated static let description = IntentDescription("暂停或恢复剪贴板记录")

    @Parameter(title: "操作", default: .pause)
    var action: MonitoringAction

    @Parameter(title: "暂停时长（分钟）")
    var duration: Int?

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("\(\.$action) 剪贴板记录")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        switch action {
        case .pause:
            await MainActor.run {
                ClipboardService.shared.pauseRecording()
            }
            return .result(value: "已暂停剪贴板记录")

        case .resume:
            await MainActor.run {
                ClipboardService.shared.resumeRecording()
            }
            return .result(value: "已恢复剪贴板记录")

        case .pauseFor:
            let mins = duration ?? 5
            await MainActor.run {
                ClipboardService.shared.pauseRecording(for: TimeInterval(mins * 60))
            }
            return .result(value: "已暂停剪贴板记录 \(mins) 分钟")
        }
    }
}

struct PasteFromHistory: AppIntent {
    nonisolated static let title: LocalizedStringResource = "粘贴历史记录"
    nonisolated static let description = IntentDescription("将历史记录中的内容粘贴到当前应用")

    @Parameter(title: "剪贴板项目")
    var item: ClipboardItemEntity

    @Parameter(title: "纯文本模式", default: false)
    var asPlainText: Bool

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("粘贴 \(\.$item)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let items = await DeckDataStore.shared.fetchItems(ids: [item.itemId])
        guard let clipboardItem = items.first else {
            return .result(value: "未找到该记录")
        }

        await MainActor.run {
            _ = ClipboardService.shared.paste(clipboardItem, asPlainText: asPlainText)
        }

        return .result(value: "已复制到剪贴板: \(String(item.content.prefix(30)))")
    }
}

struct DeleteClipboardItem: AppIntent {
    nonisolated static let title: LocalizedStringResource = "删除剪贴板记录"
    nonisolated static let description = IntentDescription("删除指定的剪贴板历史记录")

    @Parameter(title: "剪贴板项目")
    var item: ClipboardItemEntity

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("删除 \(\.$item)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        await DeckDataStore.shared.deleteItemById(id: item.itemId)
        return .result(value: "已删除记录")
    }
}

struct GetClipboardStats: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取剪贴板统计"
    nonisolated static let description = IntentDescription("获取剪贴板使用统计信息")

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let total = await DeckDataStore.shared.getCount(typeFilter: nil)
        let textCount = await DeckDataStore.shared.getCount(typeFilter: ["text", "code"])
        let imageCount = await DeckDataStore.shared.getCount(typeFilter: ["image"])
        let fileCount = await DeckDataStore.shared.getCount(typeFilter: ["file"])
        let urlCount = await DeckDataStore.shared.getCount(typeFilter: ["url"])

        let stats = """
        剪贴板统计
        总计: \(total) 条
        文本: \(textCount) 条
        图片: \(imageCount) 条
        文件: \(fileCount) 条
        链接: \(urlCount) 条
        """

        return .result(value: stats)
    }
}

struct OCRFromClipboard: AppIntent {
    nonisolated static let title: LocalizedStringResource = "OCR 识别图片"
    nonisolated static let description = IntentDescription("对剪贴板中最近的图片进行文字识别")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let items = await DeckDataStore.shared.fetchRecent(count: 1, typeFilter: ["image"])
        guard let item = items.first else {
            return .result(value: "没有找到图片")
        }

        if !item.searchText.isEmpty && item.searchText != "图片" {
            return .result(value: item.searchText)
        }

        guard let imageData = item.resolvedData() else {
            return .result(value: "无法读取图片数据")
        }

        let ocrResult: String = await withCheckedContinuation { continuation in
            OCRService.shared.recognizeText(from: imageData) { result in
                if let text = result, !text.isEmpty {
                    continuation.resume(returning: text)
                } else {
                    continuation.resume(returning: "无法识别图片中的文字")
                }
            }
        }

        return .result(value: ocrResult)
    }
}

struct DeckShortcuts: AppShortcutsProvider {
    nonisolated static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetRecentText(),
            phrases: [
                "用 \(.applicationName) 获取最近的文本",
                "用 \(.applicationName) 获取文本",
                "\(.applicationName) 最近的文本"
            ],
            shortTitle: "获取文本",
            systemImageName: "doc.text"
        )
        
        AppShortcut(
            intent: GetRecentURLs(),
            phrases: [
                "用 \(.applicationName) 获取最近的链接",
                "用 \(.applicationName) 获取链接",
                "\(.applicationName) 最近的链接"
            ],
            shortTitle: "获取链接",
            systemImageName: "link"
        )
        
        AppShortcut(
            intent: GetRecentImage(),
            phrases: [
                "用 \(.applicationName) 获取最近的图片",
                "用 \(.applicationName) 获取图片",
                "\(.applicationName) 最近的图片"
            ],
            shortTitle: "获取图片",
            systemImageName: "photo"
        )
        
        AppShortcut(
            intent: SearchClipboard(),
            phrases: [
                "用 \(.applicationName) 搜索剪贴板",
                "用 \(.applicationName) 搜索",
                "在 \(.applicationName) 中查找"
            ],
            shortTitle: "搜索",
            systemImageName: "magnifyingglass"
        )

        AppShortcut(
            intent: ToggleClipboardMonitoring(),
            phrases: [
                "用 \(.applicationName) 暂停记录",
                "暂停 \(.applicationName)",
                "\(.applicationName) 暂停",
                "用 \(.applicationName) 恢复记录",
                "恢复 \(.applicationName)"
            ],
            shortTitle: "暂停/恢复",
            systemImageName: "pause.circle"
        )

        AppShortcut(
            intent: OCRFromClipboard(),
            phrases: [
                "用 \(.applicationName) 识别图片",
                "\(.applicationName) OCR",
                "用 \(.applicationName) 识别剪贴板图片"
            ],
            shortTitle: "OCR 识别",
            systemImageName: "text.viewfinder"
        )

        AppShortcut(
            intent: GetClipboardStats(),
            phrases: [
                "用 \(.applicationName) 查看统计",
                "\(.applicationName) 统计信息",
                "查看 \(.applicationName) 有多少条记录"
            ],
            shortTitle: "统计",
            systemImageName: "chart.bar"
        )
    }
}
