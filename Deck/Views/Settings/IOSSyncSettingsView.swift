// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

struct IOSSyncSettingsView: View {
    @State private var iosSync = DeckUserDefaults.iosSyncEnabled
    @Bindable private var service = IOSSyncService.shared
    @State private var pairingSaved = IOSSyncPairingStore.pairingSaved()
    @State private var newPairingCode: String?
    @State private var pairingSaveFailed = false
    @State private var showsQRCode = false
    @State private var downloadURLForQR = ""
    @State private var qrImage: NSImage?
    @State private var qrHostUnavailableMessage: String?
    @State private var shortcutExportAlertTitle = ""
    @State private var shortcutExportAlertMessage = ""
    @State private var showShortcutExportAlert = false
    @State private var isPreparingSignedShortcutExport = false

    private var portsDescription: String {
        if service.activePorts.isEmpty {
            return DeckUserDefaults.iosSyncPortHints.isEmpty ? "—" : DeckUserDefaults.iosSyncPortHints
        }
        return service.activePorts.map(String.init).joined(separator: ", ")
    }

    private var lastSyncText: String {
        guard let date = DeckUserDefaults.iosSyncLastSyncAt else { return "—" }
        return date.formatted(date: .abbreviated, time: .standard)
    }

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .iosSync,
                subtitle: NSLocalizedString("通过 iPhone 快捷指令收发剪贴板", comment: "iOS sync: page subtitle")
            )

            SettingsSection(
                NSLocalizedString("服务状态", comment: ""),
                footer: NSLocalizedString("下载：历史记录中最近一条可下发的文本、单张图片或单个仍存在的文件。上传：剪贴板为文本时走文本接口；为单个图片或文件时走二进制接口并落盘到 Application Support。暂不支持一次同步多个文件。", comment: "iOS sync channel subtitle")
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("启用 iOS 同步服务", comment: ""),
                    subtitle: NSLocalizedString("关闭后 iPhone 快捷指令将无法连接", comment: ""),
                    isOn: $iosSync
                )
                .onChange(of: iosSync) { _, value in
                    DeckUserDefaults.iosSyncEnabled = value
                    IOSSyncService.shared.applyUserDefaultsState()
                }

                SettingsRow(title: NSLocalizedString("监听状态", comment: "")) {
                    SettingsStatusLabel(
                        state: service.isListening ? .on : .off,
                        text: service.isListening ? NSLocalizedString("运行中", comment: "") : NSLocalizedString("未运行", comment: "")
                    )
                }
                SettingsValueRow(title: NSLocalizedString("本机 IPv4", comment: ""), value: service.primaryHostIPv4 ?? "—", monospaced: true)
                SettingsValueRow(title: NSLocalizedString("端口", comment: ""), value: portsDescription, monospaced: true)
                SettingsValueRow(title: NSLocalizedString("最近同步", comment: ""), value: lastSyncText, showDivider: service.lastError != nil)
                if let error = service.lastError {
                    SettingsBanner(.warning, title: NSLocalizedString("错误", comment: ""), message: error)
                        .padding(8)
                }
            }

            SettingsSection(NSLocalizedString("配对码", comment: "")) {
                SettingsRow(
                    title: NSLocalizedString("配对码", comment: ""),
                    subtitle: pairingSaved
                        ? NSLocalizedString("已生成（内容不可再次查看）", comment: "iOS sync pairing exists")
                        : NSLocalizedString("未生成", comment: "iOS sync pairing missing"),
                    showDivider: newPairingCode != nil || pairingSaveFailed
                ) {
                    Button(pairingSaved ? NSLocalizedString("重新生成", comment: "iOS sync: regenerate pairing code") : NSLocalizedString("生成", comment: "iOS sync: generate pairing code")) {
                        generatePairingCode()
                    }
                    .buttonStyle(SettingsButtonStyle())
                }

                if let code = newPairingCode {
                    SettingsStackedRow(
                        title: NSLocalizedString("新配对码（仅本次可见）", comment: ""),
                        subtitle: NSLocalizedString("请立即保存并填入 iPhone 快捷指令中的「配对码」操作。关闭此窗口后无法再次查看原文。", comment: ""),
                        showDivider: false
                    ) {
                        HStack(spacing: 8) {
                            Text(code)
                                .font(.system(size: 14, weight: .medium, design: .monospaced))
                                .foregroundStyle(SettingsColors.textPrimary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            SettingsCopyButton(value: code)
                        }
                        .padding(.leading, 10)
                        .padding(.trailing, 4)
                        .padding(.vertical, 5)
                        .background {
                            RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous)
                                .fill(SettingsColors.surfaceVariant)
                        }
                    }
                } else if pairingSaveFailed {
                    SettingsBanner(
                        .warning,
                        title: NSLocalizedString("无法保存配对码", comment: ""),
                        message: NSLocalizedString("钥匙串写入失败，请稍后重试；未成功写入时旧配对码仍然有效。", comment: "")
                    )
                    .padding(8)
                }
            }

            SettingsSection(
                NSLocalizedString("快捷指令", comment: ""),
                footer: NSLocalizedString("生成配对码后，用 iPhone 相机扫二维码并在 Safari 打开链接安装；安装过程中会提示输入配对码一次。也可将本页导出的已签名文件隔空投送到手机。", comment: "iOS sync steps")
            ) {
                if let warning = service.shortcutSigningWarning {
                    SettingsBanner(.warning, message: warning)
                        .padding(8)
                }
                SettingsRow(title: NSLocalizedString("用 iPhone 扫码安装", comment: "iOS sync: install by scanning"), showDivider: true) {
                    Button(showsQRCode ? NSLocalizedString("隐藏二维码", comment: "iOS sync: hide QR code") : NSLocalizedString("显示二维码", comment: "")) {
                        showsQRCode.toggle()
                        if showsQRCode { prepareDownloadAndQR() }
                    }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(!service.isListening || service.activePorts.isEmpty)
                }

                if showsQRCode {
                    qrCodeRow
                }

                SettingsRow(title: NSLocalizedString("保存已签名快捷指令…", comment: ""), showDivider: false) {
                    if isPreparingSignedShortcutExport {
                        SettingsStatusLabel(state: .working, text: NSLocalizedString("正在准备快捷指令…", comment: "iOS sync signed shortcut export in progress"))
                    } else {
                        Button(NSLocalizedString("保存", comment: "Save")) {
                            presentSaveSignedShortcut()
                        }
                        .buttonStyle(SettingsButtonStyle())
                    }
                }
            }

            SettingsSection(NSLocalizedString("故障排查", comment: "")) {
                SettingsRow(
                    title: NSLocalizedString("网络", comment: ""),
                    subtitle: NSLocalizedString("iPhone 与 Mac 需在同一局域网；若 Mac IP 变化请重新显示二维码安装快捷指令。若端口均被占用，检查本机安全软件或释放 38191–38194。若上传提示「暂不支持多个文件同步」，请一次只复制单个文件。", comment: "iOS sync troubleshooting network")
                )
                SettingsRow(
                    title: NSLocalizedString("无法导入快捷指令", comment: ""),
                    subtitle: NSLocalizedString("iOS 不接受未签名文件。请用相机扫二维码在 Safari 中下载，或使用本页「保存已签名快捷指令」后用隔空投送；勿直接打开仓库里的范例文件。", comment: ""),
                    showDivider: false
                )
            }
        }
        .onAppear {
            Task { await service.refreshPrimaryHostFromNetwork() }
        }
        .onReceive(Timer.publish(every: 12, on: .main, in: .common).autoconnect()) { _ in
            Task { await IOSSyncService.shared.refreshPrimaryHostFromNetwork() }
        }
        .alert(shortcutExportAlertTitle, isPresented: $showShortcutExportAlert) {
            Button(NSLocalizedString("好的", comment: ""), role: .cancel) {}
        } message: {
            Text(shortcutExportAlertMessage)
        }
    }

    private var qrCodeRow: some View {
        VStack(spacing: 10) {
            if let message = qrHostUnavailableMessage {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.warning)
                    .multilineTextAlignment(.center)
            } else if let qrImage {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 168, height: 168)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white))
                Text(downloadURLForQR)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { SettingsDivider() }
    }

    private func generatePairingCode() {
        let code = IOSSyncPairingStore.generatePairingCode()
        if IOSSyncPairingStore.saveCode(code) {
            newPairingCode = code
            pairingSaveFailed = false
            pairingSaved = true
        } else {
            newPairingCode = nil
            pairingSaveFailed = true
        }
    }

    private func presentSaveSignedShortcut() {
        Task { @MainActor in
            isPreparingSignedShortcutExport = true

            do {
                let (data, warn) = try await service.buildIOSSyncShortcutForExport()
                isPreparingSignedShortcutExport = false

                let panel = NSSavePanel()
                panel.title = NSLocalizedString("存储快捷指令", comment: "")
                panel.nameFieldStringValue = "Deck iOS Sync.shortcut"
                if let ut = UTType(filenameExtension: "shortcut") {
                    panel.allowedContentTypes = [ut]
                }
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try data.write(to: url, options: .atomic)
                if let warn {
                    shortcutExportAlertTitle = NSLocalizedString("已保存，但需注意", comment: "")
                    shortcutExportAlertMessage = warn
                    showShortcutExportAlert = true
                }
            } catch IOSSyncService.ShortcutExportError.noHostAddress {
                isPreparingSignedShortcutExport = false
                shortcutExportAlertTitle = NSLocalizedString("无法导出", comment: "")
                shortcutExportAlertMessage = NSLocalizedString("当前没有可用局域网 IPv4，请先启用服务或检查网络后再试。", comment: "")
                showShortcutExportAlert = true
            } catch {
                isPreparingSignedShortcutExport = false
                shortcutExportAlertTitle = NSLocalizedString("无法保存", comment: "")
                shortcutExportAlertMessage = error.localizedDescription
                showShortcutExportAlert = true
            }
        }
    }

    private func prepareDownloadAndQR() {
        let token = IOSSyncService.shared.rotateDownloadToken()
        guard let host = service.primaryHostIPv4 ?? IOSSyncLANNetwork.anyPrivateIPv4Address() else {
            downloadURLForQR = ""
            qrImage = nil
            qrHostUnavailableMessage = NSLocalizedString(
                "当前没有可用局域网 IPv4，无法生成有效二维码。请先启用服务或检查网络（与导出快捷指令所需条件相同）。",
                comment: ""
            )
            return
        }
        qrHostUnavailableMessage = nil
        let port = service.activePorts.first ?? 38191
        if let url = IOSSyncService.shared.shortcutDownloadURL(host: host, port: port, token: token) {
            downloadURLForQR = url
            qrImage = Self.makeQRCode(from: url)
        }
    }

    private static func makeQRCode(from string: String) -> NSImage? {
        guard let data = string.data(using: .utf8) else { return nil }
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let rep = NSBitmapImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
