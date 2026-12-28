// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The menu of an item, made when it is asked for.
enum ClipItemMenu {
    struct Context {
        let item: ClipboardItem
        let isMultiSelected: Bool
        let onStartTitleEditing: () -> Void
        let onTogglePreview: () -> Void
        let onDelete: (() -> Void)?
    }

    static func entries(for context: Context) -> [SettingsMenuEntry] {
        let menu = PanelMenuList()
        if context.isMultiSelected {
            populateSelectionMenu(menu, context: context)
        } else {
            populateSingleItemMenu(menu, context: context)
        }
        return menu.entries
    }

    // MARK: - Multi-Selection Menu

    private static func populateSelectionMenu(_ menu: PanelMenuList, context: Context) {
        let vm = DeckViewModel.shared
        let item = context.item
        let items = vm.selection(around: item)
        let count = Int64(items.count)

        menu.add(
            String.localizedStringWithFormat(NSLocalizedString("粘贴 %lld 项", comment: "Context menu: paste the selected items"), count),
            symbol: "doc.on.clipboard"
        ) {
            vm.pasteSelection(around: item)
        }

        menu.add(NSLocalizedString("以纯文本粘贴", comment: "Paste as plain text"),
            symbol: "text.alignleft"
        ) {
            vm.pasteSelection(around: item, asPlainText: true)
        }

        menu.add(
            String.localizedStringWithFormat(NSLocalizedString("复制 %lld 项", comment: "Context menu: copy the selected items"), count),
            symbol: "doc.on.doc"
        ) {
            vm.copySelection(around: item)
        }

        menu.addSeparator()

        menu.add(ClipItemContextMenuText.markImportant, symbol: "pin.fill") {
            items.compactMap(\.id).forEach { DeckDataStore.shared.updateItemTag(itemId: $0, tagId: DeckTag.importantTagId) }
        }

        let userTags = vm.tags.filter { !$0.isSystem }
        if !userTags.isEmpty {
            let tagMenu = PanelMenuList()
            for tag in userTags {
                tagMenu.add(tag.name, icon: .dot(tag.color)) {
                    items.compactMap(\.id).forEach { DeckDataStore.shared.updateItemTag(itemId: $0, tagId: tag.id) }
                }
            }
            menu.addSubmenu(NSLocalizedString("添加到分组", comment: "Add to group"), symbol: "folder.badge.plus", tagMenu)
        }

        menu.addSeparator()

        menu.add(
            String.localizedStringWithFormat(NSLocalizedString("删除 %lld 项…", comment: "Context menu: delete the selected items, after a question"), count),
            symbol: "trash", isDestructive: true
        ) {
            context.onDelete?()
        }
    }

    // MARK: - Single-Item Menu

    private static func populateSingleItemMenu(_ menu: PanelMenuList, context: Context) {
        let vm = DeckViewModel.shared
        let item = context.item
        let hasOCRText = item.hasOCRTextForImage

        menu.add(vm.pasteTitle, symbol: "doc.on.clipboard") {
            vm.pasteSelection(around: item)
        }

        if item.pasteboardType.isText() {
            menu.add(NSLocalizedString("以纯文本粘贴", comment: "Paste as plain text"), symbol: "text.alignleft") {
                vm.pasteSelection(around: item, asPlainText: true)
            }
        }

        menu.add(NSLocalizedString("复制", comment: "Copy"), symbol: "doc.on.doc") {
            vm.copySelection(around: item)
        }

        menu.add(ClipItemContextMenuText.rename, symbol: "pencil") {
            context.onStartTitleEditing()
        }

        if hasOCRText {
            menu.add(ClipItemContextMenuText.pasteOCRText, symbol: "text.insert") {
                vm.pasteItem(item, asPlainText: true)
            }
            menu.add(ClipItemContextMenuText.copyOCRText, symbol: "text.viewfinder") {
                guard let ocrText = item.ocrTextForImage else { return }
                let trimmed = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(trimmed, forType: .string)
            }
        }

        if let url = item.url {
            menu.add(ClipItemContextMenuText.openInDefaultBrowser, symbol: "safari") {
                MainWindowController.shared.closeUnlessPinned {
                    NSWorkspace.shared.open(url)
                }
            }
            if QRCodeViewModel.shouldOfferQRCode(for: url) {
                menu.add(ClipItemContextMenuText.showQRCode, symbol: "qrcode") {
                    QRCodeWindowController.shared.show(url: url, relativeTo: MainWindowController.shared.window)
                }
            }
        }

        // Edit / Open With / Filter by App
        if canEditText(item) {
            menu.add(String(localized: "编辑文本…"), symbol: "square.and.pencil") {
                ClipItemEditing.edit(item)
            }
        }

        menu.addSubmenu(String(localized: "打开方式"), symbol: "arrow.up.forward.app") { submenu in
            let apps = ClipItemOpening.apps(for: item)
            for (index, app) in apps.enumerated() {
                submenu.add(app.name, icon: .image(app.icon)) {
                    ClipItemOpening.open(item, with: app.url)
                }
                if index == 0, apps.count > 1 {
                    submenu.addSeparator()
                }
            }
        }

        if !item.appName.isEmpty {
            menu.add(String(
                    format: NSLocalizedString("显示来自“%@”的记录", comment: "Context menu: show only the items copied from this app"),
                    item.appName
                ),
                symbol: "line.3.horizontal.decrease"
            ) {
                vm.showItems(fromApp: item.appName)
            }
        }

        let isImportant = item.tagId == DeckTag.importantTagId
        menu.add(isImportant ? ClipItemContextMenuText.unmarkImportant : ClipItemContextMenuText.markImportant,
            symbol: isImportant ? "pin.slash" : "pin.fill"
        ) {
            if let itemId = item.id {
                DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: isImportant ? -1 : DeckTag.importantTagId)
            }
        }

        let isTemporary = item.isTemporary
        menu.add(isTemporary ? ClipItemContextMenuText.unmarkTemporary : ClipItemContextMenuText.markTemporary,
            symbol: "timer"
        ) {
            if let itemId = item.id {
                DeckDataStore.shared.updateItemTemporary(itemId: itemId, isTemporary: !isTemporary)
            }
        }

        menu.addSeparator()

        let userTags = vm.tags.filter { !$0.isSystem }
        if !userTags.isEmpty {
            let tagMenu = PanelMenuList()
            for tag in userTags {
                tagMenu.add(tag.name, icon: .dot(tag.color)) {
                    if let itemId = item.id {
                        DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: tag.id)
                    }
                }
            }
            tagMenu.addSeparator()
            tagMenu.add(NSLocalizedString("移出分组", comment: "Remove from group"), symbol: "xmark") {
                if let itemId = item.id {
                    DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: -1)
                }
            }
            menu.addSubmenu(NSLocalizedString("添加到分组", comment: "Add to group"), symbol: "folder.badge.plus", tagMenu)
        }

        let templateLibraries = TemplateLibraryService.libraryMenuSnapshot()
        if !templateLibraries.isEmpty {
            let libMenu = PanelMenuList()
            for library in templateLibraries {
                libMenu.add(library.name, icon: .dot(library.color)) {
                    TemplateLibraryService.shared.addItem(item, to: library)
                }
            }
            menu.addSubmenu(NSLocalizedString("添加到模版库", comment: "Add to Template Library"), symbol: "tray.and.arrow.down", libMenu)
        }

        menu.addSeparator()

        if item.pasteboardType.isText() {
            let transformMenu = PanelMenuList()
            for transform in TransformType.allCases {
                transformMenu.add(NSLocalizedString(transform.rawValue, comment: "Transform type display name"),
                    symbol: transform.icon
                ) {
                    pasteWithTransform(transform, item: item)
                }
            }
            let plugins = ScriptPluginService.shared.pluginsSnapshot()
            if !plugins.isEmpty {
                transformMenu.addSeparator()
                for plugin in plugins {
                    transformMenu.add(plugin.displayName, symbol: plugin.displayIcon) {
                        pasteWithScriptPlugin(plugin, item: item)
                    }
                }
            }
            menu.addSubmenu(NSLocalizedString("转换后粘贴", comment: "Paste with transform"), symbol: "wand.and.stars", transformMenu)
        }

        if item.itemType == .text || item.itemType == .code || item.itemType == .richText {
            let stegoMenu = PanelMenuList()
            stegoMenu.add(ClipItemContextMenuText.stegoToImage, symbol: "photo") {
                Task { await stegoEncodeToImage(item: item) }
            }
            stegoMenu.add(ClipItemContextMenuText.stegoToText, symbol: "text.badge.plus") {
                Task { await stegoEncodeToText(item: item) }
            }
            menu.addSubmenu(ClipItemContextMenuText.steganography, symbol: "lock.doc", stegoMenu)
        }

        if item.itemType == .image || item.itemType == .text || item.itemType == .code || item.itemType == .richText {
            menu.add(ClipItemContextMenuText.decodeStego, symbol: "lock.open") {
                Task { await stegoDecodeFromItem(item: item) }
            }
        }

        if DeckUserDefaults.lanSharingEnabled {
            let multipeerPeers = MultipeerService.shared.connectedPeersMenuSnapshot()
            let directPeers = DirectConnectService.shared.connectedManualPeersMenuSnapshot()
            menu.addSeparator()
            let sharePeerMenu = PanelMenuList()
            for peer in multipeerPeers {
                sharePeerMenu.add(peer.displayName,
                    symbol: peer.isSecurityModeEnabled ? "lock.desktopcomputer" : "desktopcomputer"
                ) {
                    Task { await MultipeerService.shared.sendItem(item, to: peer) }
                }
            }
            if !multipeerPeers.isEmpty && !directPeers.isEmpty {
                sharePeerMenu.addSeparator()
            }
            for peer in directPeers {
                sharePeerMenu.add(peer.displayName, symbol: "network") {
                    Task { _ = await DirectConnectService.shared.sendItem(item, to: peer) }
                }
            }
            if multipeerPeers.isEmpty && directPeers.isEmpty {
                sharePeerMenu.add(NSLocalizedString("暂无可用设备", comment: "No available devices"), isEnabled: false) {}
                sharePeerMenu.addSeparator()
                sharePeerMenu.add(NSLocalizedString("前往设置添加设备", comment: "Go to settings to add device"), symbol: "gear") {
                    SettingsWindowController.shared.showWindow(selecting: .lanSharing)
                }
            }
            menu.addSubmenu(NSLocalizedString("发送给", comment: "Send to"), symbol: "paperplane", sharePeerMenu)
        }

        menu.addSubmenu(ClipItemContextMenuText.systemShare, symbol: "square.and.arrow.up") { submenu in
            for service in SystemSharingService.cachedServices {
                submenu.add(service.title, icon: .image(service.image)) {
                    SystemSharingService.performShare(for: item, service: service)
                    MainWindowController.shared.dismissPanelAndRestoreFocus()
                }
            }
        }

        if canAskAI(item: item, hasOCRText: hasOCRText) {
            menu.addSeparator()
            menu.add(NSLocalizedString("询问 AI", comment: "Ask AI"), symbol: "sparkles") {
                AIChatWindowController.shared.showForClipboardItem(item)
            }
        }

        menu.addSeparator()
        menu.add(NSLocalizedString("删除", comment: "Delete"), symbol: "trash", isDestructive: true) {
            context.onDelete?()
        }

        menu.addSeparator()
        menu.add(NSLocalizedString("预览", comment: "Preview"), symbol: "eye") {
            context.onTogglePreview()
        }
    }

    // MARK: - Helpers

    private static func canEditText(_ item: ClipboardItem) -> Bool {
        guard !item.isUnsupported, item.pasteboardType.isText(), item.contentLength <= 1_000_000 else { return false }
        switch item.itemType {
        case .text, .code, .url, .color:
            return true
        default:
            return false
        }
    }

    private static func canAskAI(item: ClipboardItem, hasOCRText: Bool) -> Bool {
        switch item.itemType {
        case .text, .url, .code, .color:
            return true
        case .image:
            return hasOCRText
        default:
            return false
        }
    }

    private static func pasteWithTransform(_ type: TransformType, item: ClipboardItem) {
        let vm = DeckViewModel.shared
        guard let transformed = TextTransformer.shared.transform(item.searchText, type: type) else {
            vm.pasteItem(item)
            return
        }
        guard ClipboardService.shared.writeStringTransactionally(transformed) else {
            vm.pasteItem(item)
            return
        }
        MainWindowController.shared.returnToPreviousApp {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                ClipboardService.shared.simulatePaste()
                vm.consumeTemporaryItemIfNeeded(item)
            }
        }
    }

    private static func pasteWithScriptPlugin(_ plugin: ScriptPlugin, item: ClipboardItem) {
        let vm = DeckViewModel.shared
        let pluginId = plugin.id
        let input = item.searchText
        Task { @MainActor in
            let result = await ScriptPluginService.shared.executeTransformAsync(pluginId: pluginId, input: input)
            guard result.success, let output = result.output else {
                if let error = result.error {
                    await log.error("Script plugin error: \(error)")
                }
                vm.pasteItem(item)
                return
            }
            guard ClipboardService.shared.writeStringTransactionally(output) else {
                vm.pasteItem(item)
                return
            }
            MainWindowController.shared.returnToPreviousApp {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    ClipboardService.shared.simulatePaste()
                    vm.consumeTemporaryItemIfNeeded(item)
                }
            }
        }
    }

    private static func stegoEncodeToImage(item: ClipboardItem) async {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let imageData = try? Data(contentsOf: url) else {
            showAlert(title: String(localized: "无法读取图片"), message: String(localized: "请选择可用的图片文件。"))
            return
        }
        guard let stegoData = await SteganographyService.shared.encode(text: item.searchText, into: imageData) else {
            showAlert(title: String(localized: "隐写失败"), message: String(localized: "图片容量不足或加密失败。"))
            return
        }
        let newItem = ClipboardItem(
            pasteboardType: .png,
            data: stegoData,
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: Bundle.main.bundlePath,
            appName: "Deck",
            searchText: "",
            contentLength: stegoData.count,
            tagId: -1
        )
        DeckViewModel.shared.storeAndCopy(newItem)
    }

    private static func stegoEncodeToText(item: ClipboardItem) async {
        guard let encoded = await SteganographyService.shared.encode(text: item.searchText, asZeroWidthWithCover: nil) else {
            showAlert(title: String(localized: "隐写失败"), message: String(localized: "加密失败或内容为空。"))
            return
        }
        DeckViewModel.shared.storeAndCopy(makeTextItem(from: encoded))
    }

    private static func stegoDecodeFromItem(item: ClipboardItem) async {
        guard let decoded = await SteganographyService.shared.decodeIfPossible(from: item) else {
            showAlert(title: String(localized: "未检测到隐写内容"), message: String(localized: "请确认载体未被压缩或密钥一致。"))
            return
        }
        DeckViewModel.shared.storeAndCopy(makeTextItem(from: decoded))
    }

    private static func makeTextItem(from text: String) -> ClipboardItem {
        let attributed = NSAttributedString(string: text)
        let previewAttr = attributed.length > 250
            ? attributed.attributedSubstring(from: NSMakeRange(0, 250))
            : attributed
        let previewData = previewAttr.toData(with: .string)
        return ClipboardItem(
            pasteboardType: .string,
            data: text.data(using: .utf8) ?? Data(),
            previewData: previewData,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: Bundle.main.bundlePath,
            appName: "Deck",
            searchText: text,
            contentLength: attributed.length,
            tagId: -1
        )
    }

    private static func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "好"))
        alert.runModal()
    }
}
