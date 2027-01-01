// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The items of the context menu that edit an item, open it in an app and show others from its app.
struct ClipItemEditActions: View {
    let item: ClipboardItem

    var body: some View {
        if canEdit {
            Button(action: edit) {
                Label(String(localized: "编辑文本…"), systemImage: "square.and.pencil")
            }
        }

        Menu {
            OpenWithItems(item: item)
        } label: {
            Label(String(localized: "打开方式"), systemImage: "arrow.up.forward.app")
        }

        if !item.appName.isEmpty {
            Button {
                DeckViewModel.shared.showItems(fromApp: item.appName)
            } label: {
                Label(
                    String(format: NSLocalizedString("显示来自“%@”的记录", comment: "Context menu: show only the items copied from this app"), item.appName),
                    systemImage: "line.3.horizontal.decrease"
                )
            }
        }
    }
}

extension ClipItemEditActions {
    private var canEdit: Bool {
        guard !item.isUnsupported, item.pasteboardType.isText(), item.contentLength <= 1_000_000 else { return false }
        switch item.itemType {
        case .text, .code, .url, .color:
            return true
        default:
            return false
        }
    }

    private func edit() {
        ClipItemEditing.edit(item)
    }
}

/// Edits the text of an item in a window over the panel, which stays open behind it.
@MainActor
enum ClipItemEditing {
    static func edit(_ item: ClipboardItem) {
        guard item.isSearchTextComplete, !item.isUnsupported, item.pasteboardType.isText() else {
            NSSound.beep()
            return
        }
        let panel = MainWindowController.shared
        let panelWindow = panel.window
        panel.setOverlayActive(true)
        TextEditorWindow.shared.show(
            name: item.displayTitle ?? item.appName,
            icon: item.sourceIconFilePath.map { IconCache.shared.icon(forFile: $0) },
            text: item.searchText,
            monospaced: item.itemType == .code,
            place: { size in placement(of: size, over: panelWindow) },
            level: NSWindow.Level((panelWindow?.level.rawValue ?? NSWindow.Level.normal.rawValue) + 1),
            save: saveAction(for: item),
            onClose: {
                panel.setOverlayActive(false)
                if let panelWindow, panelWindow.isVisible { panelWindow.makeKeyAndOrderFront(nil) }
            }
        )
    }

    static func saveAction(for item: ClipboardItem) -> (String) async -> Bool {
        var current = item
        return { text in
            guard let saved = await DeckDataStore.shared.replaceText(of: current, with: text) else { return false }
            // An edit can merge into another clip. Further typing belongs to the surviving row.
            current = saved
            return true
        }
    }

    /// Where previews appear: above the horizontal panel, beside the vertical one.
    private static func placement(of size: NSSize, over panel: NSWindow?) -> NSPoint {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return .zero }
        let frame = panel.frame
        var origin: NSPoint
        if DeckViewModel.shared.layoutMode == .vertical {
            let x = DeckViewModel.shared.verticalPanelSide == .left ? frame.maxX + 10 : frame.minX - size.width - 10
            origin = NSPoint(x: x, y: frame.midY - size.height / 2)
        } else {
            origin = NSPoint(x: frame.midX - size.width / 2, y: frame.maxY + 10)
        }
        let visible = screen.visibleFrame
        origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        return origin
    }
}

/// The apps that can open an item, its default app first. They are looked up when the menu opens.
private struct OpenWithItems: View {
    let item: ClipboardItem

    var body: some View {
        let apps = ClipItemOpening.apps(for: item)
        ForEach(apps, id: \.url) { app in
            Button {
                ClipItemOpening.open(item, with: app.url)
            } label: {
                Label {
                    Text(app.name)
                } icon: {
                    Image(nsImage: app.icon)
                }
            }
            if app.url == apps.first?.url, apps.count > 1 {
                Divider()
            }
        }
    }
}

/// Opens items in other apps, as files where they have none.
@MainActor
enum ClipItemOpening {
    struct App {
        let url: URL
        let name: String
        let icon: NSImage
    }

    /// The apps for one kind of content do not change while a menu is open, and asking for them takes a while.
    private static var cache: [String: (date: Date, apps: [App])] = [:]

    static func apps(for item: ClipboardItem) -> [App] {
        let workspace = NSWorkspace.shared
        let key: String
        let lookup: () -> (URL?, [URL])
        if let url = item.url {
            key = "scheme:" + (url.scheme ?? "")
            lookup = { (workspace.urlForApplication(toOpen: url), workspace.urlsForApplications(toOpen: url)) }
        } else if item.pasteboardType == .fileURL, let file = item.filesForPaste().first {
            key = "file:" + file.pathExtension.lowercased()
            lookup = { (workspace.urlForApplication(toOpen: file), workspace.urlsForApplications(toOpen: file)) }
        } else {
            let type: UTType = item.itemType == .image ? UTType(item.imagePasteboardType.rawValue) ?? .png : .plainText
            key = "type:" + type.identifier
            lookup = { (workspace.urlForApplication(toOpen: type), workspace.urlsForApplications(toOpen: type)) }
        }
        if let cached = cache[key], cached.date.timeIntervalSinceNow > -60 { return cached.apps }

        let (preferred, all) = lookup()
        // Several copies of an app are one entry.
        var names = Set<String>()
        let others = all.filter { $0 != preferred }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let apps = ([preferred].compactMap { $0 } + others)
            .filter { names.insert($0.lastPathComponent).inserted }
            .map { App(url: $0, name: name(of: $0), icon: IconCache.shared.icon(forFile: $0.path, size: NSSize(width: 16, height: 16))) }
        cache[key] = (Date(), apps)
        return apps
    }

    /// The app's name, without the extension that Finder may be set to show.
    private static func name(of app: URL) -> String {
        let name = FileManager.default.displayName(atPath: app.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// Opens the item in `app`, or where the Mac opens such content.
    static func open(_ item: ClipboardItem, with app: URL? = nil) {
        let documents: [URL]
        if let url = item.url {
            documents = [url]
        } else if item.pasteboardType == .fileURL {
            documents = item.filesForPaste()
        } else {
            // The copy is read-only, so an app offers to save changes elsewhere instead of in a file that goes away.
            documents = (item.itemType == .image ? item.filesForPaste() : [item.makeTextFile()].compactMap { $0 })
            documents.forEach { try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: $0.path) }
        }
        guard !documents.isEmpty, !item.isUnsupported else {
            NSSound.beep()
            return
        }
        MainWindowController.shared.closeUnlessPinned {
            let configuration = NSWorkspace.OpenConfiguration()
            if let app {
                NSWorkspace.shared.open(documents, withApplicationAt: app, configuration: configuration)
            } else if documents.count == 1 {
                NSWorkspace.shared.open(documents[0])
            } else {
                documents.forEach { NSWorkspace.shared.open($0) }
            }
        }
    }
}
