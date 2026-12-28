// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

// MARK: - Tag Chip

struct TagChipView: View {
    let tag: DeckTag
    let isSelected: Bool
    var isDragging: Bool = false
    /// Whether a dragged card would get this tag if it was dropped now.
    var isDropTarget: Bool = false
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

    var body: some View {
        Button {
            guard !isDragging else { return }
            DeckViewModel.shared.selectTag(tag)
        } label: {
            label
        }
        .buttonStyle(TagPressStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { isHovered = $0 }
        .background(TagChipContextMenuInstaller(makeEntries: menuEntries))
        .animation(.easeOut(duration: 0.14), value: isHovered)
        // The grey under the pointer goes as the glass arrives, not before it.
        .animation(TagChipsView.selectionAnimation, value: isSelected)
    }

    private var label: some View {
        HStack(spacing: TagChipMetrics.textSpacing) {
            Circle()
                .fill(dotColor)
                .frame(width: TagChipMetrics.dotSize, height: TagChipMetrics.dotSize)

            Text(tag.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isSelected || isDropTarget ? .primary : .secondary)
        }
        .padding(.horizontal, TagChipMetrics.horizontalPadding)
        .padding(.vertical, TagChipMetrics.verticalPadding)
        .background {
            Capsule()
                .fill(isDropTarget ? Const.adaptiveGray(0.16, darkOpacity: 0.26) : Const.adaptiveGray(0.08, darkOpacity: 0.1))
                .opacity(isDropTarget || !isSelected && isHovered ? 1 : 0)
        }
        .modifier(TagScrollEdgeLabelBlur(edges: scrollEdges))
        .background {
            if isSelected && isDragging {
                TagSelectionCapsule()
            }
        }
        .contentShape(Capsule())
        .scaleEffect(isDropTarget ? 1.12 : 1)
        .animation(.spring(response: 0.24, dampingFraction: 0.7), value: isDropTarget)
    }

    func menuEntries() -> [SettingsMenuEntry] {
        guard !tag.isSystem else { return [] }

        let menu = PanelMenuList()
        menu.add(NSLocalizedString("编辑", comment: "Tag menu: edit"), symbol: "pencil") {
            DeckViewModel.shared.startEditingTag(tag)
        }
        if DeckUserDefaults.lanSharingEnabled {
            menu.addSubmenu(NSLocalizedString("共享分组", comment: "Tag menu: share tag"), symbol: "paperplane", addDevices)
        }
        menu.addSeparator()
        menu.add(.custom { close in
            let picker = TagColorPicker(selected: tag.colorIndex) { index in
                close()
                updateTagColor(index)
            }
            return .init(view: AnyView(picker), size: TagColorPicker.size)
        })
        menu.addSeparator()
        menu.add(NSLocalizedString("删除", comment: "Tag menu: delete"), symbol: "trash", isDestructive: true) {
            DeckViewModel.shared.removeTag(tag)
        }
        return menu.entries
    }

    private func addDevices(to menu: PanelMenuList) {
        let dataStore = DeckDataStore.shared
        let multipeerService = MultipeerService.shared
        let directConnectService = DirectConnectService.shared
        let multipeerPeers = multipeerService.connectedPeers
        let directPeers = directConnectService.manualPeers.filter(\.isConnected)

        for peer in multipeerPeers {
            menu.add(peer.displayName, symbol: peer.isSecurityModeEnabled ? "lock.desktopcomputer" : "desktopcomputer") {
                Task {
                    let items = await dataStore.fetchAllItemsForTag(tag.id)
                    guard !items.isEmpty else { return }
                    let ok = await multipeerService.sendGroup(tag, items: items, to: peer)
                    if !ok {
                        await log.warn("Multipeer sendGroup failed for \(peer.displayName)")
                    }
                }
            }
        }
        menu.addSeparator()
        for peer in directPeers {
            menu.add(peer.displayName, symbol: "network") {
                Task {
                    let items = await dataStore.fetchAllItemsForTag(tag.id)
                    guard !items.isEmpty else { return }
                    for item in items {
                        _ = await directConnectService.sendItem(item, to: peer)
                    }
                }
            }
        }
        if multipeerPeers.isEmpty && directPeers.isEmpty {
            menu.add(NSLocalizedString("暂无可用设备", comment: "Tag share menu: no devices"), isEnabled: false) {}
            menu.addSeparator()
            menu.add(NSLocalizedString("前往设置添加设备", comment: "Tag share menu: open settings to add a device"), symbol: "gear") {
                SettingsWindowController.shared.toggleWindow()
            }
        }
    }

    private func updateTagColor(_ colorIndex: Int) {
        guard DeckTag.colorPalette.indices.contains(colorIndex) else { return }
        DeckViewModel.shared.updateTag(tag, color: DeckTag.colorPalette[colorIndex])
    }
}
