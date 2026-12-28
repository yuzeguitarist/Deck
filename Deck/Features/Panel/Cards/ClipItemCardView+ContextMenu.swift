// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

extension ClipItemCardView {
    
    @ViewBuilder
    func contextMenuContent(hasOCRText: Bool) -> some View {
        Button {
            vm.pasteSelection(around: item)
        } label: {
            Label(vm.pasteTitle, systemImage: "doc.on.clipboard")
        }
        
        if item.pasteboardType.isText() {
            Button {
                vm.pasteSelection(around: item, asPlainText: true)
            } label: {
                Label("以纯文本粘贴", systemImage: "text.alignleft")
            }
        }
        
        Button {
            vm.copySelection(around: item)
        } label: {
            Label("复制", systemImage: "doc.on.doc")
        }

        Button {
            startTitleEditing()
        } label: {
            Label(ClipItemContextMenuText.rename, systemImage: "pencil")
        }

        if hasOCRText {
            Button {
                vm.pasteItem(item, asPlainText: true)
            } label: {
                Label(ClipItemContextMenuText.pasteOCRText, systemImage: "text.insert")
            }

            Button {
                guard let ocrText = item.ocrTextForImage else { return }
                copyOCRTextToClipboard(ocrText)
            } label: {
                Label(ClipItemContextMenuText.copyOCRText, systemImage: "text.viewfinder")
            }
        }

        if let url = item.url {
            Button {
                openURLFromPanel(url)
            } label: {
                Label(ClipItemContextMenuText.openInDefaultBrowser, systemImage: "safari")
            }

            if QRCodeViewModel.shouldOfferQRCode(for: url) {
                Button {
                    QRCodeWindowController.shared.show(url: url, relativeTo: MainWindowController.shared.window)
                } label: {
                    Label(ClipItemContextMenuText.showQRCode, systemImage: "qrcode")
                }
            }
        }

        ClipItemEditActions(item: item)

        let isImportant = item.tagId == DeckTag.importantTagId
        Button {
            if let itemId = item.id {
                let targetTagId = isImportant ? -1 : DeckTag.importantTagId
                DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: targetTagId)
            }
        } label: {
            Label(
                isImportant ? ClipItemContextMenuText.unmarkImportant : ClipItemContextMenuText.markImportant,
                systemImage: isImportant ? "pin.slash" : "pin.fill"
            )
        }

        let isTemporary = item.isTemporary
        Button {
            if let itemId = item.id {
                DeckDataStore.shared.updateItemTemporary(itemId: itemId, isTemporary: !isTemporary)
            }
        } label: {
            Label(
                isTemporary ? ClipItemContextMenuText.unmarkTemporary : ClipItemContextMenuText.markTemporary,
                systemImage: isTemporary ? "timer" : "timer"
            )
        }
        
        Divider()
        
        let userTags = vm.tags.filter { !$0.isSystem }
        if !userTags.isEmpty {
            Menu {
                ForEach(userTags) { tag in
                    Button {
                        if let itemId = item.id {
                            DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: tag.id)
                        }
                    } label: {
                        HStack {
                            Circle()
                                .fill(tag.color)
                                .frame(width: 8, height: 8)
                            Text(tag.name)
                        }
                    }
                }
                
                Divider()
                
                Button {
                    if let itemId = item.id {
                        DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: -1)
                    }
                } label: {
                    Label("移出分组", systemImage: "xmark")
                }
            } label: {
                Label("添加到分组", systemImage: "folder.badge.plus")
            }
        }

        let templateLibraries = TemplateLibraryService.libraryMenuSnapshot()
        if !templateLibraries.isEmpty {
            Menu {
                ForEach(templateLibraries) { library in
                    Button {
                        TemplateLibraryService.shared.addItem(item, to: library)
                    } label: {
                        HStack {
                            Circle()
                                .fill(library.color)
                                .frame(width: 8, height: 8)
                            Text(library.name)
                        }
                    }
                }

            } label: {
                Label(NSLocalizedString("添加到模版库", comment: "Add to Template Library"), systemImage: "tray.and.arrow.down")
            }
        }

        Divider()

        if item.pasteboardType.isText() {
            Menu {
                ForEach(TransformType.allCases) { transform in
                    Button {
                        pasteWithTransform(transform)
                    } label: {
                        Label(NSLocalizedString(transform.rawValue, comment: "Transform type display name"), systemImage: transform.icon)
                    }
                }

                let plugins = ScriptPluginService.shared.pluginsSnapshot()
                if !plugins.isEmpty {
                    Divider()

                    ForEach(plugins) { plugin in
                        Button {
                            pasteWithScriptPlugin(plugin)
                        } label: {
                            Label(plugin.displayName, systemImage: plugin.displayIcon)
                        }
                    }
                }
            } label: {
                Label("转换后粘贴", systemImage: "wand.and.stars")
            }
        }

        if item.itemType == .text || item.itemType == .code || item.itemType == .richText {
            Menu {
                Button {
                    Task { await stegoEncodeToImage() }
                } label: {
                    Label(ClipItemContextMenuText.stegoToImage, systemImage: "photo")
                }

                Button {
                    Task { await stegoEncodeToText() }
                } label: {
                    Label(ClipItemContextMenuText.stegoToText, systemImage: "text.badge.plus")
                }
            } label: {
                Label(ClipItemContextMenuText.steganography, systemImage: "lock.doc")
            }
        }

        if item.itemType == .image || item.itemType == .text || item.itemType == .code || item.itemType == .richText {
            Button {
                Task { await stegoDecodeFromItem() }
            } label: {
                Label(ClipItemContextMenuText.decodeStego, systemImage: "lock.open")
            }
        }
        
        if DeckUserDefaults.lanSharingEnabled {
            let multipeerPeers = MultipeerService.shared.connectedPeersMenuSnapshot()
            let directPeers = DirectConnectService.shared.connectedManualPeersMenuSnapshot()
            let hasMultipeerPeers = !multipeerPeers.isEmpty
            let hasDirectPeers = !directPeers.isEmpty

            Divider()

            Menu {
                if hasMultipeerPeers {
                    ForEach(multipeerPeers) { peer in
                        Button {
                            Task {
                                await MultipeerService.shared.sendItem(item, to: peer)
                            }
                        } label: {
                            Label(
                                peer.displayName,
                                systemImage: peer.isSecurityModeEnabled ? "lock.desktopcomputer" : "desktopcomputer"
                            )
                        }
                    }
                }

                if hasDirectPeers {
                    if hasMultipeerPeers {
                        Divider()
                    }
                    ForEach(directPeers) { peer in
                        Button {
                            Task {
                                _ = await DirectConnectService.shared.sendItem(item, to: peer)
                            }
                        } label: {
                            Label(peer.displayName, systemImage: "network")
                        }
                    }
                }

                if !hasMultipeerPeers && !hasDirectPeers {
                    Text("暂无可用设备")
                        .foregroundStyle(.secondary)
                    Divider()
                    Button {
                        SettingsWindowController.shared.showWindow(selecting: .lanSharing)
                    } label: {
                        Label("前往设置添加设备", systemImage: "gear")
                    }
                }
            } label: {
                Label("发送给", systemImage: "paperplane")
            }
        }

        Menu {
            ForEach(Array(SystemSharingService.cachedServices.enumerated()), id: \.offset) { _, service in
                Button {
                    SystemSharingService.performShare(for: item, service: service)
                    MainWindowController.shared.dismissPanelAndRestoreFocus()
                } label: {
                    Label {
                        Text(service.title)
                    } icon: {
                        Image(nsImage: service.image)
                    }
                }
            }
        } label: {
            Label(ClipItemContextMenuText.systemShare, systemImage: "square.and.arrow.up")
        }

        if canAskAI(hasOCRText: hasOCRText) {
            Divider()
            Button {
                AIChatWindowController.shared.showForClipboardItem(item)
            } label: {
                Label("询问 AI", systemImage: "sparkles")
            }
        }

        Divider()

        Button(role: .destructive) {
            onDelete?()
        } label: {
            Label("删除", systemImage: "trash")
        }

        Divider()

        Button {
            showPreview.toggle()
        } label: {
            Label("预览", systemImage: "eye")
        }
    }
    
    func pasteWithTransform(_ type: TransformType) {
        guard let transformed = TextTransformer.shared.transform(item.searchText, type: type) else {
            // If transform fails, paste original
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

    func openURLFromPanel(_ url: URL) {
        MainWindowController.shared.closeUnlessPinned {
            NSWorkspace.shared.open(url)
        }
    }

    func copyOCRTextToClipboard(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(trimmed, forType: .string)
    }

    func pasteWithScriptPlugin(_ plugin: ScriptPlugin) {
        let pluginId = plugin.id
        let input = item.searchText

        Task { @MainActor in
            let result = await ScriptPluginService.shared.executeTransformAsync(
                pluginId: pluginId,
                input: input
            )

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
}
