// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
                subtitle: NSLocalizedString("与附近的 Mac 共享剪贴板内容", comment: "Can be discovered by nearby Deck devices")
            )

            SettingsSection(
                NSLocalizedString("共享设置", comment: "Sharing settings"),
                footer: isEnabled ? NSLocalizedString("若要使新名称生效，请关闭局域网共享，然后重新启用。", comment: "LAN device name apply hint") : nil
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
                SettingsBanner(
                    .info,
                    title: NSLocalizedString("局域网共享已升级至加密协议 v3", comment: "LAN sharing v3 breaking upgrade banner title"),
                    message: NSLocalizedString("自 1.4.8 版本起，局域网共享采用全新端到端加密与身份认证协议，不再兼容 1.4.7 及更早版本。请将所有设备升级至 1.4.8 或更高版本后使用。", comment: "LAN sharing v3 breaking upgrade banner message")
                )

                if multipeerService.isLikelyOnVPN {
                    SettingsBanner(
                        .warning,
                        title: NSLocalizedString("VPN 已连接", comment: "VPN detected"),
                        message: NSLocalizedString("使用 VPN 时，可能无法发现附近的设备。请手动添加设备。", comment: "Auto-discovery may be affected, use manual add device to connect via IP")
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
            footer: isSecurityModeEnabled ? NSLocalizedString("传输的内容经过端到端加密", comment: "All data encrypted with AES-GCM") : nil
        ) {
            if entries.isEmpty {
                SettingsEmptyRow(title: NSLocalizedString("没有设备", comment: "No connected Deck devices"))
            }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                deviceRow(entry, showDivider: index < entries.count - 1)
            }
        } accessory: {
            SettingsIconButton(systemName: "arrow.clockwise", help: NSLocalizedString("重新搜索", comment: "Refresh search")) {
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
        if !peer.isProtocolCompatible {
            Text(NSLocalizedString("请升级至 1.4.8+", comment: "LAN sharing: peer version incompatible"))
                .font(.system(size: SettingsMetrics.subtitleFontSize))
                .foregroundStyle(SettingsColors.danger)
        } else if multipeerService.connectingPeers.contains(peer.id) {
            SettingsStatusLabel(state: .working, text: NSLocalizedString("正在连接…", comment: "Connecting..."))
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
            entries.append(.item(NSLocalizedString("重新连接", comment: "Reconnect"), icon: .symbol("arrow.clockwise")) {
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
        var parts: [String] = [NSLocalizedString("自动连接", comment: "Remembered peer auto reconnect")]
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
                ? NSLocalizedString("输入另一台设备的 IP 地址。在安全模式中，两台设备需要交换配对密钥。", comment: "Manual IP connection instructions with security mode")
                : NSLocalizedString("输入另一台设备的 IP 地址。Deck 会在接收内容前询问。", comment: "Manual IP connection instructions without security mode")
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
        SettingsSection(NSLocalizedString("此 Mac", comment: "Local network")) {
            let addresses = multipeerService.localIPAddresses
            if addresses.isEmpty {
                SettingsEmptyRow(title: NSLocalizedString("未连接到网络", comment: "Cannot get local IP address"))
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
            SettingsRow(title: NSLocalizedString("此设备的密钥", comment: "Your key (send to peer)")) {
                HStack(spacing: 6) {
                    Text(peer.psk)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                    SettingsCopyButton(value: peer.psk, isSensitive: true)
                }
            }
            SettingsRow(title: NSLocalizedString("另一台设备的密钥", comment: "Peer's key"), showDivider: showDivider) {
                HStack(spacing: 8) {
                    SettingsTextField(placeholder: NSLocalizedString("输入密钥", comment: "Paste peer's key"), text: $peerKey, monospaced: true)
                        .frame(width: 200)
                    Button(NSLocalizedString("更新", comment: "Update")) {
                        if DirectConnectService.shared.updatePSK(for: peer.ipAddress, psk: peerKey) {
                            onDone()
                        }
                    }
                    .buttonStyle(SettingsButtonStyle(role: .primary))
                    .disabled(peerKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
