// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Combine

struct LANSharingSettingsView: View {
    @State private var isEnabled = DeckUserDefaults.lanSharingEnabled
    @State private var deviceName = DeckUserDefaults.lanSharingDeviceName
    @State private var multipeerService = MultipeerService.shared
    @State private var directConnectService = DirectConnectService.shared
    /// Single shared clock for all peer rows (avoid per-row 1s timers).
    @State private var lanPeerListTick = Date()

    @State private var manualIPAddress = ""
    @State private var manualDeviceName = ""

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsCard {
                    SettingsSection(NSLocalizedString("共享设置", comment: "Sharing settings")) {
                        SettingsToggleRow(
                            icon: "wifi",
                            iconColor: .blue,
                            title: NSLocalizedString("启用局域网共享", comment: "Enable LAN sharing"),
                            subtitle: NSLocalizedString("开启后可被附近的 Deck 设备发现", comment: "Can be discovered by nearby Deck devices"),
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
                            HStack(spacing: 12) {
                                Image(systemName: "person.crop.rectangle")
                                    .font(.system(size: 16))
                                    .foregroundStyle(.purple)
                                    .frame(width: 24)

                                Text(NSLocalizedString("设备名称", comment: "Device name"))
                                    .font(.system(size: 14))
                                    .foregroundStyle(SettingsColors.textPrimary)

                                Spacer()

                                TextField(NSLocalizedString("设备名称", comment: "Device name"), text: $deviceName)
                                    .textFieldStyle(.plain)
                                    .multilineTextAlignment(.trailing)
                                    .font(.system(size: 13))
                                    .foregroundStyle(SettingsColors.textSecondary)
                                    .frame(maxWidth: 180)
                                    .onChange(of: deviceName) { _, newValue in
                                        DeckUserDefaults.lanSharingDeviceName = newValue
                                    }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)

                            Text(NSLocalizedString("为降低局域网共享在系统网络栈上的重建频率，运行中的设备名称会在下次重新开启局域网共享后对外生效。", comment: "LAN device name apply hint"))
                                .font(.system(size: 12))
                                .foregroundStyle(SettingsColors.textTertiary)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 12)
                        }
                    }
                }

                if isEnabled {
                    if multipeerService.isLikelyOnVPN {
                        SettingsCard {
                            SettingsRow(
                                icon: "exclamationmark.triangle.fill",
                                iconColor: .orange,
                                title: NSLocalizedString("检测到 VPN 连接", comment: "VPN detected"),
                                subtitle: NSLocalizedString("自动发现可能受影响，请使用下方「手动添加设备」功能通过 IP 直连。", comment: "Auto-discovery may be affected, use manual add device to connect via IP"),
                                showDivider: false
                            ) {
                                EmptyView()
                            }
                        }
                    }

                    SettingsSection(NSLocalizedString("本机网络", comment: "Local network")) {
                        VStack(alignment: .leading, spacing: 0) {
                            if multipeerService.localIPAddresses.isEmpty {
                                HStack {
                                    Spacer()
                                    Text(NSLocalizedString("无法获取本机 IP 地址", comment: "Cannot get local IP address"))
                                        .font(.system(size: 13))
                                        .foregroundStyle(SettingsColors.textTertiary)
                                    Spacer()
                                }
                                .padding(.horizontal, 16)
                                .padding(.bottom, 16)
                            } else {
                                ForEach(Array(multipeerService.localIPAddresses.enumerated()), id: \.element) { index, address in
                                    VStack(spacing: 0) {
                                        HStack {
                                            Text(address)
                                                .font(.system(size: 13, design: .monospaced))
                                                .foregroundStyle(SettingsColors.textPrimary)
                                            Spacer()
                                            let ip = address.components(separatedBy: ": ").last ?? address
                                            CopyIconButton(
                                                value: ip,
                                                helpText: NSLocalizedString("复制 IP 地址", comment: "Copy IP address"),
                                                color: SettingsColors.accent
                                            )
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 10)

                                        if index < multipeerService.localIPAddresses.count - 1 {
                                            SettingsDivider()
                                        }
                                    }
                                }
                            }
                        }
                    }

                    SettingsSection(NSLocalizedString("手动添加设备", comment: "Manual add device")) {
                        VStack(alignment: .leading, spacing: 0) {
                            SettingsRow(title: NSLocalizedString("IP 地址", comment: "IP address"), showDivider: false) {
                                TextField(NSLocalizedString("192.168.1.100", comment: "Example IP"), text: $manualIPAddress)
                                    .textFieldStyle(.plain)
                                    .multilineTextAlignment(.trailing)
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundStyle(SettingsColors.textSecondary)
                                    .frame(maxWidth: 150)
                            }

                            SettingsDivider()

                            SettingsRow(title: NSLocalizedString("设备名称", comment: "Device name"), showDivider: false) {
                                TextField(NSLocalizedString("可选", comment: "Optional"), text: $manualDeviceName)
                                    .textFieldStyle(.plain)
                                    .multilineTextAlignment(.trailing)
                                    .font(.system(size: 13))
                                    .foregroundStyle(SettingsColors.textSecondary)
                                    .frame(maxWidth: 150)
                            }

                            let canAddManualDevice = !manualIPAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            SettingsDivider()

                            HStack {
                                Spacer()
                                Button {
                                    addManualDevice()
                                } label: {
                                    Label(NSLocalizedString("添加设备", comment: "Add device"), systemImage: "plus")
                                }
                                .buttonStyle(.bordered)
                                .disabled(!canAddManualDevice)
                            }
                            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                            .padding(.vertical, 10)

                            SettingsDivider()

                            SettingsHintRow(
                                DeckUserDefaults.securityModeEnabled
                                    ? NSLocalizedString("输入对方设备的局域网 IP 地址进行直接连接。安全模式下需要与对方互换配对密钥完成认证。", comment: "Manual IP connection instructions with security mode")
                                    : NSLocalizedString("输入对方设备的局域网 IP 地址进行直接连接。收到内容时会弹窗确认。", comment: "Manual IP connection instructions without security mode"),
                                showDivider: false
                            )
                        }
                    }

                    if !directConnectService.manualPeers.isEmpty {
                        SettingsSection(NSLocalizedString("IP 直连设备", comment: "Direct IP connection devices")) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(directConnectService.manualPeers.enumerated()), id: \.element.id) { index, peer in
                                    ManualPeerRow(peer: peer)

                                    if index < directConnectService.manualPeers.count - 1 {
                                        SettingsDivider()
                                    }
                                }
                            }
                        } accessory: {
                            Text(String(format: NSLocalizedString("%d 个设备", comment: "Devices count"), directConnectService.manualPeers.count))
                                .font(.system(size: 12))
                                .foregroundStyle(SettingsColors.textTertiary)
                        }
                    }

                    if !multipeerService.rememberedPeers.isEmpty {
                        SettingsSection(NSLocalizedString("已记住设备", comment: "Remembered devices")) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(multipeerService.rememberedPeers.enumerated()), id: \.element.id) { index, peer in
                                    RememberedPeerRow(peer: peer)

                                    if index < multipeerService.rememberedPeers.count - 1 {
                                        SettingsDivider()
                                    }
                                }
                            }
                        } accessory: {
                            Text(String(format: NSLocalizedString("%d 个设备", comment: "Devices count"), multipeerService.rememberedPeers.count))
                                .font(.system(size: 12))
                                .foregroundStyle(SettingsColors.textTertiary)
                        }
                    }

                    SettingsSection(NSLocalizedString("已连接设备", comment: "Connected devices")) {
                        VStack(alignment: .leading, spacing: 0) {
                            if multipeerService.connectedPeers.isEmpty {
                                HStack {
                                    Spacer()
                                    Text(NSLocalizedString("暂无已连接的 Deck 设备", comment: "No connected Deck devices"))
                                        .font(.system(size: 13))
                                        .foregroundStyle(SettingsColors.textSecondary)
                                        .padding(.vertical, 24)
                                    Spacer()
                                }
                            } else {
                                ForEach(Array(multipeerService.connectedPeers.enumerated()), id: \.element.id) { index, peer in
                                    PeerRow(peer: peer, now: lanPeerListTick, isConnected: true, isConnecting: false)

                                    if index < multipeerService.connectedPeers.count - 1 {
                                        SettingsDivider()
                                    }
                                }
                            }
                        }
                    } accessory: {
                        Text(String(format: NSLocalizedString("%d 个设备", comment: "Devices count"), multipeerService.connectedPeers.count))
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsColors.textTertiary)
                            .padding(.trailing, 4)

                        SettingsIconButton(systemName: "arrow.clockwise", help: NSLocalizedString("刷新搜索", comment: "Refresh search")) {
                            multipeerService.refreshDiscovery()
                        }
                    }

                    let disconnectedPeers = multipeerService.discoveredPeers.filter { peer in
                        !multipeerService.connectedPeers.contains(where: { $0.id == peer.id })
                    }

                    if !disconnectedPeers.isEmpty {
                        SettingsSection(NSLocalizedString("发现的设备", comment: "Discovered devices")) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(disconnectedPeers.enumerated()), id: \.element.id) { index, peer in
                                    let isConnecting = multipeerService.connectingPeers.contains(peer.id)
                                    let rejectedRetryAt = multipeerService.rejectedPeersRetryAt[peer.id]
                                    PeerRow(
                                        peer: peer,
                                        now: lanPeerListTick,
                                        isConnected: false,
                                        isConnecting: isConnecting,
                                        rejectedRetryAt: rejectedRetryAt
                                    ) {
                                        multipeerService.connectToPeer(peer)
                                    }

                                    if index < disconnectedPeers.count - 1 {
                                        SettingsDivider()
                                    }
                                }
                            }
                        } accessory: {
                            Text(String(format: NSLocalizedString("%d 个设备", comment: "Devices count"), disconnectedPeers.count))
                                .font(.system(size: 12))
                                .foregroundStyle(SettingsColors.textTertiary)
                        }
                    }

                    SettingsCard {
                        SettingsInfoContent(
                            icon: DeckUserDefaults.securityModeEnabled ? "lock.shield.fill" : "shield.checkered",
                            iconColor: DeckUserDefaults.securityModeEnabled ? .green : .blue,
                            title: DeckUserDefaults.securityModeEnabled ? NSLocalizedString("安全模式", comment: "Security mode") : NSLocalizedString("普通模式", comment: "Normal mode"),
                            items: DeckUserDefaults.securityModeEnabled ? [
                                NSLocalizedString("自动发现的设备需要确认后才能连接", comment: "Discovered devices require confirmation"),
                                NSLocalizedString("IP 直连需要互换配对密钥完成认证", comment: "Direct IP requires PSK exchange"),
                                NSLocalizedString("所有传输数据使用 AES-GCM 端到端加密", comment: "All data encrypted with AES-GCM"),
                                NSLocalizedString("需要 TOTP 动态验证码", comment: "Requires TOTP verification"),
                                NSLocalizedString("未知连接请求会被自动拒绝", comment: "Unknown requests are rejected")
                            ] : [
                                NSLocalizedString("自动发现的设备需要确认后才能连接", comment: "Discovered devices require confirmation"),
                                NSLocalizedString("IP 直连后收到内容会弹窗确认", comment: "Direct IP shows confirmation"),
                                NSLocalizedString("类似 AirDrop 的接收体验", comment: "Similar to AirDrop experience"),
                                NSLocalizedString("未知连接请求会被自动拒绝", comment: "Unknown requests are rejected")
                            ]
                        )
                    }
                }
            }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { tick in
            guard isEnabled else { return }
            lanPeerListTick = tick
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

    private func addManualDevice() {
        let ip = manualIPAddress.trimmingCharacters(in: .whitespaces)
        let name = manualDeviceName.trimmingCharacters(in: .whitespaces)
        directConnectService.addManualPeer(ipAddress: ip, displayName: name)
        manualIPAddress = ""
        manualDeviceName = ""
    }
}

// MARK: - Copy Button

private struct CopyIconButton: View {
    let value: String
    let helpText: String
    let color: Color
    var size: CGFloat = 12

    @State private var isCopied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button {
            handleCopy()
        } label: {
            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    private func handleCopy() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)

        withAnimation(.easeInOut(duration: 0.18)) {
            isCopied = true
        }

        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isCopied = false
                }
            }
        }
    }
}


// MARK: - Remembered Peer Row

private struct RememberedPeerRow: View {
    let peer: RememberedLANPeer
    @State private var multipeerService = MultipeerService.shared

    private var subtitle: String {
        var parts: [String] = []

        if peer.deviceId == nil {
            parts.append(NSLocalizedString("旧版兼容模式", comment: "Legacy compatibility mode"))
        } else {
            parts.append(NSLocalizedString("已记住，下次会自动连接", comment: "Remembered peer auto reconnect"))
        }

        if let appVersion = peer.appVersion, !appVersion.isEmpty {
            parts.append(String(format: NSLocalizedString("版本 %@", comment: "Remembered peer version"), appVersion))
        }

        if let lastSeenAt = peer.lastSeenAt {
            parts.append(
                String(
                    format: NSLocalizedString("上次见到 %@", comment: "Remembered peer last seen"),
                    lastSeenAt.formatted(date: .numeric, time: .shortened)
                )
            )
        }

        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 16))
                .foregroundStyle(SettingsColors.accent)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(peer.displayName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(SettingsColors.textPrimary)

                    if peer.isSecurityModeEnabled {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                }

                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsColors.textSecondary)
            }

            Spacer()

            Button {
                multipeerService.forgetRememberedPeer(peer)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help(NSLocalizedString("忘记此设备", comment: "Forget this device"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - Manual Peer Row

private struct ManualPeerRow: View {
    let peer: DirectConnectService.ManualPeer
    @State private var directConnectService = DirectConnectService.shared
    @State private var showPSKPopover = false

    private var isSecurityModeEnabled: Bool {
        DeckUserDefaults.securityModeEnabled
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "network")
                .font(.system(size: 16))
                .foregroundStyle(peer.isConnected ? SettingsColors.accent : SettingsColors.textSecondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(peer.displayName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(SettingsColors.textPrimary)

                    if peer.isConnected && isSecurityModeEnabled {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.green)
                    }
                }

                Text(peer.ipAddress)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(SettingsColors.textSecondary)
            }

            Spacer()

            HStack(spacing: 8) {
                if isSecurityModeEnabled {
                    Button {
                        showPSKPopover = true
                    } label: {
                        Image(systemName: "key.horizontal")
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsColors.accent)
                    }
                    .buttonStyle(.plain)
                    .help(NSLocalizedString("配对密钥", comment: "Pairing key"))
                    .popover(isPresented: $showPSKPopover) {
                        PSKPopoverView(peer: peer)
                    }
                }

                if peer.isConnected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.green)
                } else {
                    Button {
                        directConnectService.reconnectPeer(peer)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsColors.accent)
                    }
                    .buttonStyle(.plain)
                    .help(NSLocalizedString("重连", comment: "Reconnect"))
                }

                Button {
                    directConnectService.removeManualPeer(peer)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .help(NSLocalizedString("删除", comment: "Delete"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - PSK Popover View

private struct PSKPopoverView: View {
    let peer: DirectConnectService.ManualPeer
    @State private var directConnectService = DirectConnectService.shared
    @State private var peerPSK = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(NSLocalizedString("配对密钥", comment: "Pairing key"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(SettingsColors.textPrimary)

            VStack(alignment: .leading, spacing: 8) {
                Text(NSLocalizedString("你的密钥（发给对方）", comment: "Your key (send to peer)"))
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)

                HStack {
                    Text(peer.psk)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(SettingsColors.textPrimary)
                        .textSelection(.enabled)

                    Spacer()

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(peer.psk, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsColors.accent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .background(SettingsColors.surfaceVariant)
                .cornerRadius(6)
            }

            Rectangle()
                .fill(SettingsColors.divider)
                .frame(height: 1)

            VStack(alignment: .leading, spacing: 8) {
                Text(NSLocalizedString("对方的密钥", comment: "Peer's key"))
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)

                TextField(NSLocalizedString("粘贴对方的密钥", comment: "Paste peer's key"), text: $peerPSK)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }

            HStack {
                Spacer()
                Button(NSLocalizedString("取消", comment: "Cancel")) {
                    dismiss()
                }
                .foregroundStyle(SettingsColors.textSecondary)

                Button(NSLocalizedString("更新", comment: "Update")) {
                    if !peerPSK.isEmpty {
                        directConnectService.updatePSK(for: peer.ipAddress, psk: peerPSK)
                    }
                    dismiss()
                }
                .foregroundStyle(SettingsColors.accent)
                .disabled(peerPSK.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 280)
        .background(SettingsColors.surface)
    }
}

// MARK: - Peer Row

private struct PeerRow: View {
    let peer: PeerDevice
    /// Shared wall clock from parent (single timer for the whole list).
    let now: Date
    let isConnected: Bool
    var isConnecting: Bool = false
    var rejectedRetryAt: Date? = nil
    var onRetry: (() -> Void)?

    private var rejectedRetrySeconds: Int? {
        guard let rejectedRetryAt, !isConnected else { return nil }
        let remaining = Int(ceil(rejectedRetryAt.timeIntervalSince(now)))
        return remaining > 0 ? remaining : nil
    }

    private var rejectedStatusText: String? {
        guard let seconds = rejectedRetrySeconds else { return nil }
        let intervalText = localizedRetryInterval(seconds: seconds)
        return String(
            format: NSLocalizedString("已拒绝，%@后重试", comment: "Status: rejected and manual retry delay"),
            intervalText
        )
    }

    private var isRetryReady: Bool {
        guard let rejectedRetryAt, !isConnected else { return false }
        return rejectedRetryAt <= now
    }

    private func localizedRetryInterval(seconds: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 1
        formatter.zeroFormattingBehavior = .dropAll
        formatter.allowedUnits = seconds >= 60 ? [.minute] : [.second]
        let safeSeconds = max(1, seconds)
        return formatter.string(from: TimeInterval(safeSeconds)) ?? "\(safeSeconds)s"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 16))
                .foregroundStyle(isConnected ? SettingsColors.accent : SettingsColors.textSecondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                Text(peer.displayName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(SettingsColors.textPrimary)

                if peer.isSecurityModeEnabled {
                    Text(NSLocalizedString("安全模式已启用", comment: "Security mode enabled"))
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }

            Spacer()

            HStack(spacing: 8) {
                if peer.isSecurityModeEnabled {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                }

                if isConnected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.green)
                } else if let rejectedStatusText {
                    Text(rejectedStatusText)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                } else if isConnecting {
                    ProgressView()
                        .controlSize(.mini)
                    Text(NSLocalizedString("连接中...", comment: "Connecting..."))
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsColors.textSecondary)
                } else if isRetryReady {
                    Button {
                        onRetry?()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                            Text(NSLocalizedString("重试", comment: "Retry"))
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsColors.accent)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        onRetry?()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                            Text(NSLocalizedString("连接", comment: "Connect"))
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsColors.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

#Preview {
    LANSharingSettingsView()
        .frame(width: 550, height: 700)
}
