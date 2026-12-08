// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

// MARK: - Tag Chip

struct TagChipView: View {
    let tag: DeckTag
    let isSelected: Bool
    var isDragging: Bool = false
    let scrollEdges: TagScrollEdges
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    private var dotColor: Color {
        // "All" uses a fixed light gray in dark mode so it does not blend into the selected background
        if tag.id == 1, colorScheme == .dark {
            return Color(red: 0.82, green: 0.82, blue: 0.86)
        }
        return tag.color
    }

    private static let contextMenuColorRows: [[Int]] = [
        Array(1...9),
        [10, 11, 12, 13, 14, 15, 16, 17, 0]
    ]

    var body: some View {
        Button {
            guard !isDragging else { return }
            DeckViewModel.shared.selectTag(tag)
        } label: {
            label
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { isHovered = $0 }
        .background(TagChipContextMenuInstaller(makeMenu: makeTagContextMenu))
        .animation(.easeOut(duration: 0.16), value: isHovered)
    }

    private var label: some View {
        HStack(spacing: TagChipMetrics.textSpacing) {
            Circle()
                .fill(dotColor)
                .frame(width: TagChipMetrics.dotSize, height: TagChipMetrics.dotSize)

            Text(tag.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
        .padding(.horizontal, TagChipMetrics.horizontalPadding)
        .padding(.vertical, TagChipMetrics.verticalPadding)
        .background {
            Capsule().fill(!isSelected && isHovered ? Const.adaptiveGray(0.08, darkOpacity: 0.1) : .clear)
        }
        .modifier(TagScrollEdgeLabelBlur(edges: scrollEdges))
        .background {
            if isSelected && isDragging {
                TagSelectionCapsule()
            }
        }
        .contentShape(Capsule())
    }

    private func makeTagContextMenu() -> NSMenu? {
        guard !tag.isSystem else { return nil }

        let menu = DeckContextMenu()
        menu.autoenablesItems = false

        menu.addItem(
            makeActionItem(
                title: NSLocalizedString("编辑", comment: "Tag menu: edit"),
                systemImage: "pencil",
                retainedBy: menu
            ) {
                DeckViewModel.shared.startEditingTag(tag)
            }
        )

        if DeckUserDefaults.lanSharingEnabled {
            menu.addItem(.separator())

            let shareTitle = NSLocalizedString("共享分组", comment: "Tag menu: share tag")
            let shareItem = NSMenuItem(title: shareTitle, action: nil, keyEquivalent: "")
            shareItem.image = NSImage(systemSymbolName: "paperplane", accessibilityDescription: shareTitle)
            shareItem.submenu = makeShareSubmenu(retainedBy: menu)
            menu.addItem(shareItem)
        }

        menu.addItem(.separator())

        let deleteItem = makeActionItem(
            title: NSLocalizedString("删除", comment: "Tag menu: delete"),
            systemImage: "trash",
            retainedBy: menu
        ) {
            DeckViewModel.shared.removeTag(tag)
        }
        menu.addItem(deleteItem)

        menu.addItem(.separator())

        let colorPickerItem = NSMenuItem()
        colorPickerItem.view = TagColorPickerMenuView(
            selectedColorIndex: tag.colorIndex,
            paletteRows: Self.contextMenuColorRows
        ) { selectedColorIndex in
            updateTagColor(selectedColorIndex)
        }
        menu.addItem(colorPickerItem)

        return menu
    }

    private func makeShareSubmenu(retainedBy menu: DeckContextMenu) -> NSMenu {
        let submenu = NSMenu()
        let dataStore = DeckDataStore.shared
        let multipeerService = MultipeerService.shared
        let directConnectService = DirectConnectService.shared
        let multipeerPeers = multipeerService.connectedPeers
        let directPeers = directConnectService.manualPeers.filter(\.isConnected)

        if !multipeerPeers.isEmpty {
            for peer in multipeerPeers {
                let item = makeActionItem(
                    title: peer.displayName,
                    systemImage: peer.isSecurityModeEnabled ? "lock.desktopcomputer" : "desktopcomputer",
                    retainedBy: menu
                ) {
                    Task {
                        let items = await dataStore.fetchAllItemsForTag(tag.id)
                        guard !items.isEmpty else { return }
                        let ok = await multipeerService.sendGroup(tag, items: items, to: peer)
                        if !ok {
                            await log.warn("Multipeer sendGroup failed for \(peer.displayName)")
                        }
                    }
                }
                submenu.addItem(item)
            }
        }

        if !directPeers.isEmpty {
            if !multipeerPeers.isEmpty {
                submenu.addItem(.separator())
            }
            for peer in directPeers {
                let item = makeActionItem(
                    title: peer.displayName,
                    systemImage: "network",
                    retainedBy: menu
                ) {
                    Task {
                        let items = await dataStore.fetchAllItemsForTag(tag.id)
                        guard !items.isEmpty else { return }
                        for item in items {
                            _ = await directConnectService.sendItem(item, to: peer)
                        }
                    }
                }
                submenu.addItem(item)
            }
        }

        if multipeerPeers.isEmpty && directPeers.isEmpty {
            let emptyItem = NSMenuItem(title: NSLocalizedString("暂无可用设备", comment: "Tag share menu: no devices"), action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            submenu.addItem(emptyItem)
            submenu.addItem(.separator())
            submenu.addItem(
                makeActionItem(
                    title: NSLocalizedString("前往设置添加设备", comment: "Tag share menu: open settings to add a device"),
                    systemImage: "gear",
                    retainedBy: menu
                ) {
                    SettingsWindowController.shared.toggleWindow()
                }
            )
        }

        return submenu
    }

    private func makeActionItem(
        title: String,
        systemImage: String? = nil,
        retainedBy menu: DeckContextMenu,
        action: @escaping () -> Void
    ) -> NSMenuItem {
        let handler = MenuActionHandler(action: action)
        menu.retainedTargets.append(handler)

        let item = NSMenuItem(title: title, action: #selector(MenuActionHandler.invoke(_:)), keyEquivalent: "")
        item.target = handler
        if let systemImage {
            item.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: title)
        }
        return item
    }

    private func updateTagColor(_ colorIndex: Int) {
        guard DeckTag.colorPalette.indices.contains(colorIndex) else { return }
        DeckViewModel.shared.updateTag(tag, color: DeckTag.colorPalette[colorIndex])
    }
}
