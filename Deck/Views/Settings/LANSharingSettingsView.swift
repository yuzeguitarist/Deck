// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import MultipeerConnectivity
import SwiftUI

struct LANSharingSettingsView: View {
    @State private var isEnabled = DeckUserDefaults.lanSharingEnabled
    @State private var deviceName = DeckUserDefaults.lanSharingDeviceName
    @State private var multipeerService = MultipeerService.shared
    @State private var directConnectService = DirectConnectService.shared
    /// One clock for every row's countdown, rather than a timer per row.
    @State private var now = Date()
    @State private var manualIPAddress = ""
    @State private var manualDeviceName = ""
    @State private var pairingPeerID: UUID?

    private var isSecurityModeEnabled: Bool {
        DeckUserDefaults.securityModeEnabled
    }

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .lanSharing,
                subtitle: NSLocalizedString("开启后可被附近的 Deck 设备发现", comment: "Can be discovered by nearby Deck devices")
            )

            SettingsSection(
                NSLocalizedString("共享设置", comment: "Sharing settings"),
                footer: isEnabled ? NSLocalizedString("为降低局域网共享在系统网络栈上的重建频率，运行中的设备名称会在下次重新开启局域网共享后对外生效。", comment: "LAN device name apply hint") : nil
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("启用局域网共享", comment: "Enable LAN sharing"),
                    isOn: $isEnabled,
                    showDivider: isEnabled
                )
                .onChange(of: isEnabled) { _, newValue in
                    DeckUserDefaults.lanSharingEnabled = newValue
                    if newValue {
                        multipeerService.start()
                        directConnectService.start()
                    } else {
                        multipeerService.stop()
                        directConnectService.stop()
                    }
                }

                if isEnabled {
                    SettingsRow(title: NSLocalizedString("设备名称", comment: "Device name"), showDivider: false) {
                        SettingsTextField(placeholder: NSLocalizedString("设备名称", comment: "Device name"), text: $deviceName)
                            .frame(width: 200)
                            .onChange(of: deviceName) { _, newValue in
                                DeckUserDefaults.lanSharingDeviceName = newValue
                            }
                    }
                }
            }

            if isEnabled {
                if multipeerService.isLikelyOnVPN {
                    SettingsBanner(
                        .warning,
                        title: NSLocalizedString("检测到 VPN 连接", comment: "VPN detected"),
                        message: NSLocalizedString("自动发现可能受影响，请使用下方「手动添加设备」功能通过 IP 直连。", comment: "Auto-discovery may be affected, use manual add device to connect via IP")
                    )
                }

                devicesSection
                manualSection
                localNetworkSection
            }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { tick in
            guard isEnabled else { return }
            now = tick
        }
        .onAppear {
            if isEnabled {
                if !multipeerService.isRunning {
                    multipeerService.start()
                }
                if !directConnectService.isListening {
                    directConnectService.start()
                }
            }
        }
    }

    // MARK: - Devices

    private enum DeviceEntry: Identifiable {
        case connected(PeerDevice)
        case discovered(PeerDevice)
        case manual(DirectConnectService.ManualPeer)
        case remembered(RememberedLANPeer)

        var id: String {
            switch self {
            case .connected(let peer): return "c:" + peer.id.displayName + String(peer.id.hash)
            case .discovered(let peer): return "d:" + peer.id.displayName + String(peer.id.hash)
            case .manual(let peer): return "m:" + peer.id.uuidString
            case .remembered(let peer): return "r:" + peer.id
            }
        }
    }

    private var deviceEntries: [DeviceEntry] {
        let connected = multipeerService.connectedPeers
        let discovered = multipeerService.discoveredPeers.filter { peer in !connected.contains { $0.id == peer.id } }
        return connected.map(DeviceEntry.connected)
            + discovered.map(DeviceEntry.discovered)
            + directConnectService.manualPeers.map(DeviceEntry.manual)
            + multipeerService.rememberedPeers.map(DeviceEntry.remembered)
    }

    private var devicesSection: some View {
        let entries = deviceEntries
        return SettingsSection(
            NSLocalizedString("设备", comment: "LAN sharing: devices section"),
            footer: isSecurityModeEnabled ? NSLocalizedString("所有传输数据使用 AES-GCM 端到端加密", comment: "All data encrypted with AES-GCM") : nil
        ) {
            if entries.isEmpty {
                SettingsEmptyRow(title: NSLocalizedString("暂无已连接的 Deck 设备", comment: "No connected Deck devices"))
            }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                deviceRow(entry, showDivider: index < entries.count - 1)
            }
        } accessory: {
            SettingsIconButton(systemName: "arrow.clockwise", help: NSLocalizedString("刷新搜索", comment: "Refresh search")) {
                multipeerService.refreshDiscovery()
            }
        }
    }

    @ViewBuilder
    private func deviceRow(_ entry: DeviceEntry, showDivider: Bool) -> some View {
        switch entry {
        case .connected(let peer):
            SettingsItemRow(
                icon: SettingsItemIcon(source: .tile(symbol: "desktopcomputer", top: "56B8FF", bottom: "0A7AF0")),
                title: peer.displayName,
                subtitle: peer.isSecurityModeEnabled ? NSLocalizedString("安全模式已启用", comment: "Security mode enabled") : nil,
                showDivider: showDivider
            ) {
                SettingsStatusLabel(state: .on, text: NSLocalizedString("已连接", comment: "LAN sharing: connected"))
            }
        case .discovered(let peer):
            SettingsItemRow(
                icon: SettingsItemIcon(source: .tile(symbol: "desktopcomputer", top: "8E8E93", bottom: "636366")),
                title: peer.displayName,
                subtitle: peer.isSecurityModeEnabled ? NSLocalizedString("安全模式已启用", comment: "Security mode enabled") : nil,
                showDivider: showDivider
            ) {
                discoveredTrailing(peer)
            }
        case .manual(let peer):
            SettingsItemRow(
                icon: SettingsItemIcon(source: .tile(symbol: "network", top: peer.isConnected ? "56B8FF" : "8E8E93", bottom: peer.isConnected ? "0A7AF0" : "636366")),
                title: peer.displayName.isEmpty ? peer.ipAddress : peer.displayName,
                subtitle: peer.ipAddress,
                showDivider: showDivider || pairingPeerID == peer.id
            ) {
                HStack(spacing: 6) {
                    if peer.isConnected {
                        SettingsStatusLabel(state: .on, text: NSLocalizedString("已连接", comment: "LAN sharing: connected"))
                    }
                    SettingsMoreButton {
                        manualPeerMenu(peer)
                    }
                }
            }
            if pairingPeerID == peer.id {
                PairingKeyRows(peer: peer, showDivider: showDivider) {
                    pairingPeerID = nil
                }
            }
        case .remembered(let peer):
            SettingsItemRow(
                icon: SettingsItemIcon(source: .tile(symbol: "clock.arrow.circlepath", top: "8E8E93", bottom: "636366")),
                title: peer.displayName,
                subtitle: rememberedSubtitle(peer),
                showDivider: showDivider
            ) {
                SettingsMoreButton {
                    [.destructive(NSLocalizedString("忘记此设备", comment: "Forget this device"), icon: .symbol("trash")) {
                        multipeerService.forgetRememberedPeer(peer)
                    }]
                }
            }
        }
    }

    @ViewBuilder
    private func discoveredTrailing(_ peer: PeerDevice) -> some View {
        if multipeerService.connectingPeers.contains(peer.id) {
            SettingsStatusLabel(state: .working, text: NSLocalizedString("连接中...", comment: "Connecting..."))
        } else if let retryAt = multipeerService.rejectedPeersRetryAt[peer.id], retryAt > now {
            Text(String(
                format: NSLocalizedString("已拒绝，%@后重试", comment: "Status: rejected and manual retry delay"),
                Self.retryInterval(seconds: Int(ceil(retryAt.timeIntervalSince(now))))
            ))
            .font(.system(size: SettingsMetrics.subtitleFontSize))
            .foregroundStyle(SettingsColors.danger)
        } else {
            Button(multipeerService.rejectedPeersRetryAt[peer.id] == nil
                   ? NSLocalizedString("连接", comment: "Connect")
                   : NSLocalizedString("重试", comment: "Retry")) {
                multipeerService.connectToPeer(peer)
            }
            .buttonStyle(SettingsButtonStyle())
        }
    }

    private func manualPeerMenu(_ peer: DirectConnectService.ManualPeer) -> [SettingsMenuEntry] {
        var entries: [SettingsMenuEntry] = []
        if !peer.isConnected {
            entries.append(.item(NSLocalizedString("重连", comment: "Reconnect"), icon: .symbol("arrow.clockwise")) {
                directConnectService.reconnectPeer(peer)
            })
        }
        if isSecurityModeEnabled {
            entries.append(.item(NSLocalizedString("配对密钥", comment: "Pairing key"), icon: .symbol("key.horizontal")) {
                pairingPeerID = pairingPeerID == peer.id ? nil : peer.id
            })
        }
        entries.append(.separator)
        entries.append(.destructive(NSLocalizedString("删除", comment: "Delete"), icon: .symbol("trash")) {
            directConnectService.removeManualPeer(peer)
        })
        return entries
    }

    private func rememberedSubtitle(_ peer: RememberedLANPeer) -> String {
        var parts: [String] = []
        if peer.deviceId == nil {
            parts.append(NSLocalizedString("旧版兼容模式", comment: "Legacy compatibility mode"))
        } else {
            parts.append(NSLocalizedString("已记住，下次会自动连接", comment: "Remembered peer auto reconnect"))
        }
        if let lastSeenAt = peer.lastSeenAt {
            parts.append(String(
                format: NSLocalizedString("上次见到 %@", comment: "Remembered peer last seen"),
                lastSeenAt.formatted(date: .numeric, time: .shortened)
            ))
        }
        return parts.joined(separator: " · ")
    }

    private static func retryInterval(seconds: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 1
        formatter.zeroFormattingBehavior = .dropAll
        formatter.allowedUnits = seconds >= 60 ? [.minute] : [.second]
        let safeSeconds = max(1, seconds)
        return formatter.string(from: TimeInterval(safeSeconds)) ?? "\(safeSeconds)s"
    }

    // MARK: - Manual connection

    private var manualSection: some View {
        SettingsSection(
            NSLocalizedString("手动添加设备", comment: "Manual add device"),
            footer: isSecurityModeEnabled
                ? NSLocalizedString("输入对方设备的局域网 IP 地址进行直接连接。安全模式下需要与对方互换配对密钥完成认证。", comment: "Manual IP connection instructions with security mode")
                : NSLocalizedString("输入对方设备的局域网 IP 地址进行直接连接。收到内容时会弹窗确认。", comment: "Manual IP connection instructions without security mode")
        ) {
            HStack(spacing: 8) {
                SettingsTextField(placeholder: NSLocalizedString("192.168.1.100", comment: "Example IP"), text: $manualIPAddress, monospaced: true, onSubmit: addManualDevice)
                    .frame(width: 160)
                SettingsTextField(placeholder: NSLocalizedString("设备名称（可选）", comment: "LAN sharing: optional device name"), text: $manualDeviceName, onSubmit: addManualDevice)
                Button(NSLocalizedString("添加设备", comment: "Add device"), action: addManualDevice)
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(manualIPAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, 10)
        }
    }

    private func addManualDevice() {
        let ip = manualIPAddress.trimmingCharacters(in: .whitespaces)
        guard !ip.isEmpty else { return }
        directConnectService.addManualPeer(ipAddress: ip, displayName: manualDeviceName.trimmingCharacters(in: .whitespaces))
        manualIPAddress = ""
        manualDeviceName = ""
    }

    // MARK: - This Mac

    private var localNetworkSection: some View {
        SettingsSection(NSLocalizedString("本机网络", comment: "Local network")) {
            let addresses = multipeerService.localIPAddresses
            if addresses.isEmpty {
                SettingsEmptyRow(title: NSLocalizedString("无法获取本机 IP 地址", comment: "Cannot get local IP address"))
            }
            ForEach(Array(addresses.enumerated()), id: \.element) { index, address in
                SettingsRow(title: address, showDivider: index < addresses.count - 1) {
                    SettingsCopyButton(
                        value: address.components(separatedBy: ": ").last ?? address,
                        help: NSLocalizedString("复制 IP 地址", comment: "Copy IP address")
                    )
                }
            }
        }
    }
}

/// Exchanging pairing keys with a device added by IP, under its row.
private struct PairingKeyRows: View {
    let peer: DirectConnectService.ManualPeer
    var showDivider = true
    let onDone: () -> Void
    @State private var peerKey = ""

    var body: some View {
        Group {
            SettingsRow(title: NSLocalizedString("你的密钥（发给对方）", comment: "Your key (send to peer)")) {
                HStack(spacing: 6) {
                    Text(peer.psk)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                    SettingsCopyButton(value: peer.psk)
                }
            }
            SettingsRow(title: NSLocalizedString("对方的密钥", comment: "Peer's key"), showDivider: showDivider) {
                HStack(spacing: 8) {
                    SettingsTextField(placeholder: NSLocalizedString("粘贴对方的密钥", comment: "Paste peer's key"), text: $peerKey, monospaced: true)
                        .frame(width: 200)
                    Button(NSLocalizedString("更新", comment: "Update")) {
                        DirectConnectService.shared.updatePSK(for: peer.ipAddress, psk: peerKey)
                        onDone()
                    }
                    .buttonStyle(SettingsButtonStyle(role: .primary))
                    .disabled(peerKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
