// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import SwiftUI

/// The devices that take part, and how each of them is connected.
struct SyncDevicesSettingsSection: View {
    @State private var service = CloudSyncService.shared
    @State private var removed: DeviceProfile?
    /// Whether the other paired devices have to be added again.
    @State private var isPaired = false

    var body: some View {
        SettingsSection(NSLocalizedString("设备", comment: "LAN sharing: devices section")) {
            if service.devices.isEmpty {
                SettingsEmptyRow(title: NSLocalizedString("没有设备", comment: "No connected Deck devices"))
            }
            ForEach(service.devices) { device in
                let isThisMac = device.id == service.thisDevice
                let way = service.nearbyDevices[device.id]
                SettingsItemRow(
                    icon: SettingsItemIcon(source: .tile(symbol: device.model.symbol, top: "8E8E93", bottom: "636366")),
                    title: device.name,
                    subtitle: isThisMac
                        ? NSLocalizedString("此 Mac", comment: "Local network")
                        : way != nil ? nil : String(
                            format: NSLocalizedString("上次见到 %@", comment: "Remembered peer last seen"),
                            device.seen.formatted(date: .numeric, time: .shortened)),
                    showDivider: device.id != service.devices.last?.id
                ) {
                    if !isThisMac {
                        if let way { SettingsStatusLabel(state: .on, text: way.label) }
                        SettingsMoreButton {
                            [.destructive(NSLocalizedString("移除…", comment: "Sync: remove a device")) { ask(about: device) }]
                        }
                    }
                }
            }
        }
        .alert(
            String(format: NSLocalizedString("移除“%@”？", comment: "Sync: title before a device is removed"), removed?.name ?? ""),
            isPresented: Binding { removed != nil } set: { if !$0 { removed = nil } },
            presenting: removed
        ) { device in
            Button(NSLocalizedString("移除", comment: "Remove"), role: .destructive) { Task { try? await service.remove(device.id) } }
            Button(NSLocalizedString("取消", comment: "Cancel"), role: .cancel) {}
        } message: { _ in
            Text(isPaired
                ? NSLocalizedString("此设备会保留已同步的内容。已配对的设备共用一个密钥，因此你需要重新添加其他已配对的设备。", comment: "Sync: what happens when a paired device is removed")
                : NSLocalizedString("此设备会保留已同步的内容。如果它仍使用你的 iCloud 同步，则会重新出现。", comment: "Sync: what happens when a device is removed"))
        }

        ForEach(service.devices.filter { service.changedDevices.contains($0.id) }) { device in
            SettingsBanner(
                .warning,
                message: String(
                    format: NSLocalizedString("Deck 无法确认“%@”的身份，因此没有连接。如果你在该设备上重新安装了 Deck，请移除此设备，然后重新添加。", comment: "Sync: a device has other keys than before"),
                    device.name))
        }
    }

    private func ask(about device: DeviceProfile) {
        Task {
            isPaired = await service.isPaired(with: device.id)
            removed = device
        }
    }
}

extension NearbyWay {
    fileprivate var label: String {
        switch self {
        case .network: NSLocalizedString("局域网（连接方式）", comment: "Sync: connected over the local network")
        case .bluetooth: NSLocalizedString("蓝牙", comment: "Sync: connected over Bluetooth")
        }
    }
}

extension DeviceProfile.Model {
    fileprivate var symbol: String {
        switch self {
        case .mac: "desktopcomputer"
        case .phone: "iphone"
        case .tablet: "ipad"
        }
    }
}
