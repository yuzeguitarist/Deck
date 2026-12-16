// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import ObjectiveC
import SwiftUI
import UniformTypeIdentifiers

/// Builds the full clipboard-item context menu lazily on right-click (`NSMenu`), eliminating
/// SwiftUI `.contextMenu` graph construction and service snapshots during history scrolling.
@MainActor
enum ClipItemNativeContextMenu {
    private static var associatedProxyKey: UInt8 = 0

    struct Context {
        let item: ClipboardItem
        let isMultiSelected: Bool
        let onStartTitleEditing: () -> Void
        let onTogglePreview: () -> Void
        let onDelete: (() -> Void)?
    }

    static func makeMenu(for context: Context) -> NSMenu {
        let menu = NSMenu()
        let proxy = MenuActionProxy()
        menu.delegate = proxy
        objc_setAssociatedObject(menu, &associatedProxyKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        if context.isMultiSelected {
            populateSelectionMenu(menu, proxy: proxy, context: context)
        } else {
            populateSingleItemMenu(menu, proxy: proxy, context: context)
        }
        return menu
    }

    // MARK: - Multi-Selection Menu

    private static func populateSelectionMenu(_ menu: NSMenu, proxy: MenuActionProxy, context: Context) {
        let vm = DeckViewModel.shared
        let item = context.item
        let items = vm.selection(around: item)
        let count = Int64(items.count)

        addItem(
            to: menu, proxy: proxy,
            title: String.localizedStringWithFormat(
                NSLocalizedString("粘贴 %lld 项", comment: "Context menu: paste the selected items"), count
            ),
            symbol: "doc.on.clipboard"
        ) {
            vm.pasteSelection(around: item)
        }

        addItem(
            to: menu, proxy: proxy,
            title: NSLocalizedString("以纯文本粘贴", comment: "Paste as plain text"),
            symbol: "text.alignleft"
        ) {
            vm.pasteSelection(around: item, asPlainText: true)
        }

        addItem(
            to: menu, proxy: proxy,
            title: String.localizedStringWithFormat(
                NSLocalizedString("复制 %lld 项", comment: "Context menu: copy the selected items"), count
            ),
            symbol: "doc.on.doc"
        ) {
            vm.copySelection(around: item)
        }

        menu.addItem(.separator())

        addItem(to: menu, proxy: proxy, title: ClipItemContextMenuText.markImportant, symbol: "pin.fill") {
            items.compactMap(\.id).forEach { DeckDataStore.shared.updateItemTag(itemId: $0, tagId: DeckTag.importantTagId) }
        }

        let userTags = vm.tags.filter { !$0.isSystem }
        if !userTags.isEmpty {
            let tagMenu = NSMenu()
            for tag in userTags {
                addItem(to: tagMenu, proxy: proxy, title: tag.name, symbol: nil) {
                    items.compactMap(\.id).forEach { DeckDataStore.shared.updateItemTag(itemId: $0, tagId: tag.id) }
                }
            }
            addSubmenu(to: menu, title: NSLocalizedString("添加到分组", comment: "Add to group"), symbol: "folder.badge.plus", submenu: tagMenu)
        }

        menu.addItem(.separator())

        addItem(
            to: menu, proxy: proxy,
            title: String.localizedStringWithFormat(
                NSLocalizedString("删除 %lld 项…", comment: "Context menu: delete the selected items, after a question"), count
            ),
            symbol: "trash"
        ) {
            context.onDelete?()
        }
    }

    // MARK: - Single-Item Menu

    private static func populateSingleItemMenu(_ menu: NSMenu, proxy: MenuActionProxy, context: Context) {
        let vm = DeckViewModel.shared
        let item = context.item
        let hasOCRText = item.hasOCRTextForImage

        addItem(to: menu, proxy: proxy, title: vm.pasteTitle, symbol: "doc.on.clipboard") {
            vm.pasteSelection(around: item)
        }

        if item.pasteboardType.isText() {
            addItem(to: menu, proxy: proxy, title: NSLocalizedString("以纯文本粘贴", comment: "Paste as plain text"), symbol: "text.alignleft") {
                vm.pasteSelection(around: item, asPlainText: true)
            }
        }

        addItem(to: menu, proxy: proxy, title: NSLocalizedString("复制", comment: "Copy"), symbol: "doc.on.doc") {
            vm.copySelection(around: item)
        }

        addItem(to: menu, proxy: proxy, title: ClipItemContextMenuText.rename, symbol: "pencil") {
            context.onStartTitleEditing()
        }

        if hasOCRText {
            addItem(to: menu, proxy: proxy, title: ClipItemContextMenuText.pasteOCRText, symbol: "text.insert") {
                vm.pasteItem(item, asPlainText: true)
            }
            addItem(to: menu, proxy: proxy, title: ClipItemContextMenuText.copyOCRText, symbol: "text.viewfinder") {
                guard let ocrText = item.ocrTextForImage else { return }
                let trimmed = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(trimmed, forType: .string)
            }
        }

        if let url = item.url {
            addItem(to: menu, proxy: proxy, title: ClipItemContextMenuText.openInDefaultBrowser, symbol: "safari") {
                MainWindowController.shared.closeUnlessPinned {
                    NSWorkspace.shared.open(url)
                }
            }
            if QRCodeViewModel.shouldOfferQRCode(for: url) {
                addItem(to: menu, proxy: proxy, title: ClipItemContextMenuText.showQRCode, symbol: "qrcode") {
                    QRCodeWindowController.shared.show(url: url, relativeTo: MainWindowController.shared.window)
                }
            }
        }

        // Edit / Open With / Filter by App
        if canEditText(item) {
            addItem(to: menu, proxy: proxy, title: String(localized: "编辑文本…"), symbol: "square.and.pencil") {
                ClipItemEditing.edit(item)
            }
        }

        let openWithMenu = NSMenu()
        proxy.registerLazySubmenu(openWithMenu) { submenu in
            let apps = ClipItemOpening.apps(for: item)
            for (index, app) in apps.enumerated() {
                let menuItem = addItem(to: submenu, proxy: proxy, title: app.name, symbol: nil) {
                    ClipItemOpening.open(item, with: app.url)
                }
                menuItem.image = app.icon
                if index == 0, apps.count > 1 {
                    submenu.addItem(.separator())
                }
            }
        }
        addSubmenu(to: menu, title: String(localized: "打开方式"), symbol: "arrow.up.forward.app", submenu: openWithMenu)

        if !item.appName.isEmpty {
            addItem(
                to: menu, proxy: proxy,
                title: String(
                    format: NSLocalizedString("显示来自“%@”的记录", comment: "Context menu: show only the items copied from this app"),
                    item.appName
                ),
                symbol: "line.3.horizontal.decrease"
            ) {
                vm.showItems(fromApp: item.appName)
            }
        }

        let isImportant = item.tagId == DeckTag.importantTagId
        addItem(
            to: menu, proxy: proxy,
            title: isImportant ? ClipItemContextMenuText.unmarkImportant : ClipItemContextMenuText.markImportant,
            symbol: isImportant ? "pin.slash" : "pin.fill"
        ) {
            if let itemId = item.id {
                DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: isImportant ? -1 : DeckTag.importantTagId)
            }
        }

        let isTemporary = item.isTemporary
        addItem(
            to: menu, proxy: proxy,
            title: isTemporary ? ClipItemContextMenuText.unmarkTemporary : ClipItemContextMenuText.markTemporary,
            symbol: "timer"
        ) {
            if let itemId = item.id {
                DeckDataStore.shared.updateItemTemporary(itemId: itemId, isTemporary: !isTemporary)
            }
        }

        menu.addItem(.separator())

        let userTags = vm.tags.filter { !$0.isSystem }
        if !userTags.isEmpty {
            let tagMenu = NSMenu()
            for tag in userTags {
                let menuItem = addItem(to: tagMenu, proxy: proxy, title: tag.name, symbol: nil) {
                    if let itemId = item.id {
                        DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: tag.id)
                    }
                }
                menuItem.image = dotImage(color: NSColor(tag.color))
            }
            tagMenu.addItem(.separator())
            addItem(to: tagMenu, proxy: proxy, title: NSLocalizedString("移出分组", comment: "Remove from group"), symbol: "xmark") {
                if let itemId = item.id {
                    DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: -1)
                }
            }
            addSubmenu(to: menu, title: NSLocalizedString("添加到分组", comment: "Add to group"), symbol: "folder.badge.plus", submenu: tagMenu)
        }

        let templateLibraries = TemplateLibraryService.libraryMenuSnapshot()
        if !templateLibraries.isEmpty {
            let libMenu = NSMenu()
            for library in templateLibraries {
                let menuItem = addItem(to: libMenu, proxy: proxy, title: library.name, symbol: nil) {
                    TemplateLibraryService.shared.addItem(item, to: library)
                }
                menuItem.image = dotImage(color: NSColor(library.color))
            }
            addSubmenu(to: menu, title: NSLocalizedString("添加到模版库", comment: "Add to Template Library"), symbol: "tray.and.arrow.down", submenu: libMenu)
        }

        menu.addItem(.separator())

        if item.pasteboardType.isText() {
            let transformMenu = NSMenu()
            for transform in TransformType.allCases {
                addItem(
                    to: transformMenu, proxy: proxy,
                    title: NSLocalizedString(transform.rawValue, comment: "Transform type display name"),
                    symbol: transform.icon
                ) {
                    pasteWithTransform(transform, item: item)
                }
            }
            let plugins = ScriptPluginService.shared.pluginsSnapshot()
            if !plugins.isEmpty {
                transformMenu.addItem(.separator())
                for plugin in plugins {
                    addItem(to: transformMenu, proxy: proxy, title: plugin.displayName, symbol: plugin.displayIcon) {
                        pasteWithScriptPlugin(plugin, item: item)
                    }
                }
            }
            addSubmenu(to: menu, title: NSLocalizedString("转换后粘贴", comment: "Paste with transform"), symbol: "wand.and.stars", submenu: transformMenu)
        }

        if item.itemType == .text || item.itemType == .code || item.itemType == .richText {
            let stegoMenu = NSMenu()
            addItem(to: stegoMenu, proxy: proxy, title: ClipItemContextMenuText.stegoToImage, symbol: "photo") {
                stegoEncodeToImage(item: item)
            }
            addItem(to: stegoMenu, proxy: proxy, title: ClipItemContextMenuText.stegoToText, symbol: "text.badge.plus") {
                stegoEncodeToText(item: item)
            }
            addSubmenu(to: menu, title: ClipItemContextMenuText.steganography, symbol: "lock.doc", submenu: stegoMenu)
        }

        if item.itemType == .image || item.itemType == .text || item.itemType == .code || item.itemType == .richText {
            addItem(to: menu, proxy: proxy, title: ClipItemContextMenuText.decodeStego, symbol: "lock.open") {
                stegoDecodeFromItem(item: item)
            }
        }

        if DeckUserDefaults.lanSharingEnabled {
            let multipeerPeers = MultipeerService.shared.connectedPeersMenuSnapshot()
            let directPeers = DirectConnectService.shared.connectedManualPeersMenuSnapshot()
            menu.addItem(.separator())
            let sharePeerMenu = NSMenu()
            for peer in multipeerPeers {
                addItem(
                    to: sharePeerMenu, proxy: proxy,
                    title: peer.displayName,
                    symbol: peer.isSecurityModeEnabled ? "lock.desktopcomputer" : "desktopcomputer"
                ) {
                    Task { await MultipeerService.shared.sendItem(item, to: peer) }
                }
            }
            if !multipeerPeers.isEmpty && !directPeers.isEmpty {
                sharePeerMenu.addItem(.separator())
            }
            for peer in directPeers {
                addItem(to: sharePeerMenu, proxy: proxy, title: peer.displayName, symbol: "network") {
                    Task { _ = await DirectConnectService.shared.sendItem(item, to: peer) }
                }
            }
            if multipeerPeers.isEmpty && directPeers.isEmpty {
                let emptyItem = NSMenuItem(title: NSLocalizedString("暂无可用设备", comment: "No available devices"), action: nil, keyEquivalent: "")
                emptyItem.isEnabled = false
                sharePeerMenu.addItem(emptyItem)
                sharePeerMenu.addItem(.separator())
                addItem(to: sharePeerMenu, proxy: proxy, title: NSLocalizedString("前往设置添加设备", comment: "Go to settings to add device"), symbol: "gear") {
                    SettingsWindowController.shared.showWindow(selecting: .lanSharing)
                }
            }
            addSubmenu(to: menu, title: NSLocalizedString("发送给", comment: "Send to"), symbol: "paperplane", submenu: sharePeerMenu)
        }

        let shareMenu = NSMenu()
        proxy.registerLazySubmenu(shareMenu) { submenu in
            let services = SystemSharingService.cachedServices
            for service in services {
                let menuItem = addItem(to: submenu, proxy: proxy, title: service.title, symbol: nil) {
                    SystemSharingService.performShare(for: item, service: service)
                    MainWindowController.shared.dismissPanelAndRestoreFocus()
                }
                menuItem.image = service.image
            }
        }
        addSubmenu(to: menu, title: ClipItemContextMenuText.systemShare, symbol: "square.and.arrow.up", submenu: shareMenu)

        if canAskAI(item: item, hasOCRText: hasOCRText) {
            menu.addItem(.separator())
            addItem(to: menu, proxy: proxy, title: NSLocalizedString("询问 AI", comment: "Ask AI"), symbol: "sparkles") {
                AIChatWindowController.shared.showForClipboardItem(item)
            }
        }

        menu.addItem(.separator())
        addItem(to: menu, proxy: proxy, title: NSLocalizedString("删除", comment: "Delete"), symbol: "trash") {
            context.onDelete?()
        }

        menu.addItem(.separator())
        addItem(to: menu, proxy: proxy, title: NSLocalizedString("预览", comment: "Preview"), symbol: "eye") {
            context.onTogglePreview()
        }
    }

    // MARK: - Helpers

    @discardableResult
    private static func addItem(
        to menu: NSMenu,
        proxy: MenuActionProxy,
        title: String,
        symbol: String?,
        action: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: #selector(MenuActionProxy.invoke(_:)), keyEquivalent: "")
        menuItem.target = proxy
        menuItem.representedObject = proxy.register(action)
        if let symbol {
            menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        menu.addItem(menuItem)
        return menuItem
    }

    private static func addSubmenu(to menu: NSMenu, title: String, symbol: String?, submenu: NSMenu) {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let symbol {
            parent.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        parent.submenu = submenu
        menu.addItem(parent)
    }

    private static func dotImage(color: NSColor) -> NSImage {
        let size = NSSize(width: 8, height: 8)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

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

    private static func stegoEncodeToImage(item: ClipboardItem) {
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
        guard let stegoData = SteganographyService.shared.encode(text: item.searchText, into: imageData) else {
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

    private static func stegoEncodeToText(item: ClipboardItem) {
        guard let encoded = SteganographyService.shared.encode(text: item.searchText, asZeroWidthWithCover: nil) else {
            showAlert(title: String(localized: "隐写失败"), message: String(localized: "加密失败或内容为空。"))
            return
        }
        DeckViewModel.shared.storeAndCopy(makeTextItem(from: encoded))
    }

    private static func stegoDecodeFromItem(item: ClipboardItem) {
        guard let decoded = SteganographyService.shared.decodeIfPossible(from: item) else {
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

@MainActor
private final class MenuActionProxy: NSObject, NSMenuDelegate {
    private var actions: [Int: @MainActor () -> Void] = [:]
    private var nextToken = 1
    private var lazyPopulators: [ObjectIdentifier: (populated: Bool, populate: @MainActor (NSMenu) -> Void)] = [:]

    func register(_ action: @escaping @MainActor () -> Void) -> NSNumber {
        let token = nextToken
        nextToken += 1
        actions[token] = action
        return NSNumber(value: token)
    }

    func registerLazySubmenu(_ submenu: NSMenu, populate: @escaping @MainActor (NSMenu) -> Void) {
        submenu.delegate = self
        lazyPopulators[ObjectIdentifier(submenu)] = (false, populate)
    }

    @objc func invoke(_ sender: NSMenuItem) {
        guard let token = sender.representedObject as? NSNumber,
              let action = actions[token.intValue] else { return }
        action()
    }

    func menuWillOpen(_ menu: NSMenu) {
        MainWindowController.shared.beginContextMenuOverlay()
    }

    func menuDidClose(_ menu: NSMenu) {
        MainWindowController.shared.endContextMenuOverlay()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let key = ObjectIdentifier(menu)
        guard var entry = lazyPopulators[key], !entry.populated else { return }
        entry.populated = true
        lazyPopulators[key] = entry
        entry.populate(menu)
    }
}
