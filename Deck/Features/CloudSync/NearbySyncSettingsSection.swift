// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import DeckSync
import SwiftUI

/// Sync without the internet, and the code for another device.
struct NearbySyncSettingsSection: View {
    @State private var service = CloudSyncService.shared
    @State private var isEnteringLink = false
    @State private var linkText = ""
    @State private var isJoining = false
    @State private var joinError: String?
    @State private var pendingReplacementCode: PairingCode?
    @State private var joinTask: Task<Void, Never>?
    @State private var joinGeneration = 0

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
                    subtitle: NSLocalizedString("在另一台设备上打开 Deck，扫描二维码或粘贴配对链接", comment: "Nearby sync: how to add a device"),
                    showDivider: isEnteringLink
                ) {
                    HStack(spacing: 8) {
                        Button(NSLocalizedString("输入链接", comment: "Nearby sync: button that opens the pairing link field")) {
                            service.hideCode()
                            isEnteringLink.toggle()
                            if !isEnteringLink { cancelJoin() }
                        }
                        .buttonStyle(SettingsButtonStyle())
                        .fixedSize()
                        .disabled(isJoining)

                        Button(NSLocalizedString("显示二维码", comment: "Nearby sync: button that shows the code")) {
                            if isEnteringLink {
                                isEnteringLink = false
                                cancelJoin()
                            }
                            service.showCode()
                        }
                        .buttonStyle(SettingsButtonStyle())
                        .fixedSize()
                        .disabled(isJoining)
                    }
                }
                if isEnteringLink {
                    HStack(spacing: 8) {
                        SettingsTextField(
                            placeholder: NSLocalizedString("粘贴另一台设备的配对链接", comment: "Nearby sync: placeholder for pasting a pairing link"),
                            text: $linkText,
                            monospaced: true,
                            onSubmit: joinWithLink
                        )
                        .disabled(isJoining)

                        if isJoining {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Button(NSLocalizedString("取消", comment: "Cancel")) {
                            isEnteringLink = false
                            cancelJoin()
                        }
                        .buttonStyle(SettingsButtonStyle())
                        .fixedSize()

                        Button(NSLocalizedString("连接", comment: "Connect"), action: joinWithLink)
                            .buttonStyle(SettingsButtonStyle(role: .primary))
                            .fixedSize()
                            .disabled(isJoining || linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                    .padding(.vertical, 10)
                }
            }
        }
        // Sheet rather than a transient popover so switching apps to send the pairing link does not cancel the offer.
        .sheet(isPresented: Binding { service.isShowingCode } set: { if !$0 { service.hideCode() } }) {
            PairingCodeView(code: service.pairingCode) { service.hideCode() }
        }
        .onDisappear {
            service.hideCode()
            cancelJoin()
        }
        .onChange(of: service.isNearbyOn) { _, isOn in
            if !isOn {
                isEnteringLink = false
                cancelJoin()
            }
        }
        .alert(
            NSLocalizedString("无法添加设备", comment: "Pairing link: failed"),
            isPresented: Binding { joinError != nil } set: { if !$0 { joinError = nil } }
        ) {
            Button(NSLocalizedString("好", comment: "OK")) {}
        } message: {
            Text(joinError ?? "")
        }
        .alert(
            NSLocalizedString("替换当前附近配对？", comment: "Nearby sync: alert title before replacing an existing pairing"),
            isPresented: Binding { pendingReplacementCode != nil } set: { if !$0 { pendingReplacementCode = nil } },
            presenting: pendingReplacementCode
        ) { code in
            Button(NSLocalizedString("替换配对", comment: "Nearby sync: confirm replacing the existing pairing"), role: .destructive) {
                startJoin(code, checkingExistingPairing: false)
            }
            Button(NSLocalizedString("取消", comment: "Cancel"), role: .cancel) {}
        } message: { _ in
            Text(NSLocalizedString(
                "此 Mac 已与其他附近设备配对。输入新链接会替换当前配对密钥，导致仅通过附近同步的现有设备断开连接。若要将新设备加入现有设备组，请在此 Mac 上点按“显示二维码”，并在新设备上扫描或粘贴链接。",
                comment: "Nearby sync: warning that joining a new link replaces the existing pairing key"
            ))
        }

        if service.isNearbyOn, let advice = service.bluetooth.advice {
            SettingsBanner(.warning, message: advice) {
                Button(NSLocalizedString("打开系统设置", comment: "Open System Settings"), action: openBluetoothSettings)
                    .buttonStyle(SettingsButtonStyle())
            }
        }
    }

    private func joinWithLink() {
        let text = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isJoining else { return }
        let code: PairingCode
        do {
            code = try PairingCode(text)
        } catch {
            joinError = error.advice
            return
        }
        startJoin(code, checkingExistingPairing: true)
    }

    private func startJoin(_ code: PairingCode, checkingExistingPairing: Bool) {
        joinGeneration &+= 1
        let generation = joinGeneration
        isJoining = true
        joinTask = Task {
            defer {
                if joinGeneration == generation {
                    isJoining = false
                    joinTask = nil
                }
            }
            if checkingExistingPairing, await service.hasNearbyPairing() {
                guard !Task.isCancelled, joinGeneration == generation else { return }
                pendingReplacementCode = code
                return
            }
            do {
                try await service.join(code)
                guard !Task.isCancelled, joinGeneration == generation else { return }
                linkText = ""
                isEnteringLink = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, joinGeneration == generation else { return }
                joinError = (error as? PairingError ?? .notFound).advice
            }
        }
    }

    private func cancelJoin() {
        joinGeneration &+= 1
        joinTask?.cancel()
        joinTask = nil
        isJoining = false
        pendingReplacementCode = nil
        linkText = ""
    }

    private func openBluetoothSettings() {
        let pane = service.bluetooth == .notAllowed
            ? "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth" : "x-apple.systempreferences:com.apple.BluetoothSettings"
        if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
    }
}

/// The code that another device scans or opens as a link.
struct PairingCodeView: View {
    let code: PairingCode?
    var onClose: (() -> Void)?

    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    private static let side: CGFloat = 240
    /// A camera needs a white edge of four modules.
    private static let edge: CGFloat = 18

    var body: some View {
        VStack(spacing: 12) {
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

            Text(NSLocalizedString("此二维码和配对链接只能使用一次，并在 5 分钟后更新。请勿分享。", comment: "Nearby sync: about the code"))
                .font(.system(size: SettingsMetrics.subtitleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    guard let text = code?.text else { return }
                    copyLink(text)
                } label: {
                    Label(
                        copied
                            ? NSLocalizedString("已复制", comment: "Copied")
                            : NSLocalizedString("复制配对链接", comment: "Nearby sync: copy the pairing link for another Mac"),
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(SettingsButtonStyle())
                .disabled(code == nil)

                if let onClose {
                    Button(NSLocalizedString("完成", comment: "Done"), action: onClose)
                        .buttonStyle(SettingsButtonStyle(role: .primary))
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .frame(width: Self.side + 32)
        .padding(20)
        .onChange(of: code?.text) { _, _ in
            copied = false
            resetTask?.cancel()
            resetTask = nil
        }
        .onDisappear { resetTask?.cancel() }
    }

    private func copyLink(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        // Conceal the one-time pairing secret so clipboard history does not capture or sync it.
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        pasteboard.writeObjects([item])
        copied = true
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

extension PairingError {
    var advice: String {
        switch self {
        case .malformed: NSLocalizedString("链接格式无效或已损坏。", comment: "Smart rule link is invalid")
        case .newer: NSLocalizedString("更新此 Mac 上的 Deck，然后重试。", comment: "Pairing: the code is from a newer Deck")
        case .expired, .used: NSLocalizedString("此配对码已失效。在另一台设备上显示新的配对码，然后重试。", comment: "Pairing: the code was used or is too old")
        case .notFound: NSLocalizedString("找不到显示配对码的设备。让两台设备彼此靠近，并保持配对码可见，然后重试。", comment: "Pairing: the other device was not found")
        }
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
