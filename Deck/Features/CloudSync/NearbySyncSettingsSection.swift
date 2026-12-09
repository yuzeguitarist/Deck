// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import SwiftUI

/// Sync without the internet, and the code for another device.
struct NearbySyncSettingsSection: View {
    @State private var service = CloudSyncService.shared
    @State private var isShowingCode = false

    var body: some View {
        SettingsSection(
            footer: NSLocalizedString("所有传输内容均经过加密。其他人无法识别你的设备。", comment: "Nearby sync: what others see")
        ) {
            SettingsToggleRow(
                title: NSLocalizedString("与附近的设备同步", comment: "Nearby sync: switch"),
                subtitle: NSLocalizedString("使用局域网和蓝牙，无需互联网", comment: "Nearby sync: how it works"),
                isOn: Binding { service.isNearbyOn } set: { service.setNearbyOn($0) },
                showDivider: service.isNearbyOn
            )
            if service.isNearbyOn {
                SettingsRow(
                    title: NSLocalizedString("添加设备", comment: "Nearby sync: add a device"),
                    subtitle: NSLocalizedString("在另一台设备上打开 Deck，然后扫描二维码", comment: "Nearby sync: how to add a device"),
                    showDivider: false
                ) {
                    Button(NSLocalizedString("显示二维码", comment: "Nearby sync: button that shows the code")) { isShowingCode = true }
                        .buttonStyle(SettingsButtonStyle())
                        .fixedSize()
                        .popover(isPresented: $isShowingCode, arrowEdge: .top) { PairingCodeView(code: service.pairingCode) }
                }
            }
        }
        .onChange(of: isShowingCode) { _, isShowing in
            if isShowing { service.showCode() } else { service.hideCode() }
        }
        .onChange(of: service.pairingCode) { old, new in
            // The other device has joined.
            if old != nil, new == nil { isShowingCode = false }
        }
        .onDisappear { service.hideCode() }

        if service.isNearbyOn, let advice = service.bluetooth.advice {
            SettingsBanner(.warning, message: advice) {
                Button(NSLocalizedString("打开系统设置", comment: "Open System Settings"), action: openBluetoothSettings)
                    .buttonStyle(SettingsButtonStyle())
            }
        }
    }

    private func openBluetoothSettings() {
        let pane = service.bluetooth == .notAllowed
            ? "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth" : "x-apple.systempreferences:com.apple.BluetoothSettings"
        if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
    }
}

/// The code that another device scans.
struct PairingCodeView: View {
    let code: PairingCode?

    private static let side: CGFloat = 240
    /// A camera needs a white edge of four modules.
    private static let edge: CGFloat = 18

    var body: some View {
        VStack(spacing: 10) {
            Group {
                if let image = code.flatMap({ QRCodeViewModel.generateQRCode(from: $0.text) }) {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .padding(Self.edge)
                        .accessibilityLabel(NSLocalizedString("二维码", comment: "QR code"))
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(width: Self.side, height: Self.side)
            .background(.white, in: RoundedRectangle(cornerRadius: SettingsMetrics.groupRadius, style: .continuous))

            Text(NSLocalizedString("此二维码只能使用一次，并在 5 分钟后更新。请勿分享。", comment: "Nearby sync: about the code"))
                .font(.system(size: SettingsMetrics.subtitleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: Self.side)
        .padding(16)
    }
}

extension BluetoothState {
    /// What the person can do when Bluetooth is of no use.
    fileprivate var advice: String? {
        switch self {
        case .off: NSLocalizedString("蓝牙已关闭。Deck 仅通过局域网与附近的设备同步。", comment: "Nearby sync: Bluetooth is off")
        case .notAllowed: NSLocalizedString("Deck 无法使用蓝牙，仅通过局域网与附近的设备同步。在“隐私与安全性”中允许 Deck 使用蓝牙。", comment: "Nearby sync: Bluetooth is not allowed")
        case .idle, .unsupported, .searching, .connected: nil
        }
    }
}
