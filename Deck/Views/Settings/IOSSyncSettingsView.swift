// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

struct IOSSyncSettingsView: View {
    @State private var iosSync = DeckUserDefaults.iosSyncEnabled
    @Bindable private var service = IOSSyncService.shared
    @State private var downloadURLForQR = ""
    @State private var showPairingAlert = false
    @State private var pairingCodeJustGenerated = ""
    @State private var showQRSheet = false
    @State private var qrImage: NSImage?
    @State private var qrHostUnavailableMessage: String?
    @State private var shortcutExportAlertTitle = ""
    @State private var shortcutExportAlertMessage = ""
    @State private var showShortcutExportAlert = false
    @State private var isPreparingSignedShortcutExport = false

    private var pairingStateLabel: String {
        IOSSyncPairingStore.pairingExists()
            ? NSLocalizedString("已生成（内容不可再次查看）", comment: "iOS sync pairing exists")
            : NSLocalizedString("未生成", comment: "iOS sync pairing missing")
    }

    private var portsDescription: String {
        if service.activePorts.isEmpty {
            return DeckUserDefaults.iosSyncPortHints.isEmpty
                ? "—"
                : DeckUserDefaults.iosSyncPortHints
        }
        return service.activePorts.map(String.init).joined(separator: ", ")
    }

    private var lastSyncText: String {
        guard let d = DeckUserDefaults.iosSyncLastSyncAt else { return "—" }
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .medium
        return f.string(from: d)
    }

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsCard {
                    SettingsSection(NSLocalizedString("功能说明", comment: "")) {
                        SettingsRow(
                            icon: "iphone.gen2",
                            iconColor: .blue,
                            title: NSLocalizedString("同步能力", comment: "iOS sync channel title"),
                            subtitle: NSLocalizedString("下载：历史记录中最近一条可下发的文本、单张图片或单个仍存在的文件。上传：剪贴板为文本时走文本接口；为单个图片或文件时走二进制接口并落盘到 Application Support。暂不支持一次同步多个文件。", comment: "iOS sync channel subtitle"),
                            showDivider: false
                        ) { EmptyView() }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("服务状态", comment: "")) {
                        SettingsToggleRow(
                            icon: "switch.2",
                            iconColor: .green,
                            title: NSLocalizedString("启用 iOS 同步服务", comment: ""),
                            subtitle: NSLocalizedString("关闭后 iPhone 快捷指令将无法连接", comment: ""),
                            isOn: $iosSync,
                            showDivider: true
                        )
                        .onChange(of: iosSync) { _, v in
                            DeckUserDefaults.iosSyncEnabled = v
                            IOSSyncService.shared.applyUserDefaultsState()
                        }

                        VStack(spacing: 0) {
                            statusRow(
                                title: NSLocalizedString("监听状态", comment: ""),
                                value: service.isListening
                                    ? NSLocalizedString("运行中", comment: "")
                                    : NSLocalizedString("未运行", comment: "")
                            )
                            statusRow(title: NSLocalizedString("本机 IPv4", comment: ""), value: service.primaryHostIPv4 ?? "—")
                            statusRow(title: NSLocalizedString("端口", comment: ""), value: portsDescription)
                            statusRow(title: NSLocalizedString("最近同步", comment: ""), value: lastSyncText, showDivider: service.lastError != nil)
                            if let err = service.lastError {
                                statusRow(title: NSLocalizedString("错误", comment: ""), value: err, showDivider: false)
                            }
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("配对码", comment: "")) {
                        statusRow(title: NSLocalizedString("状态", comment: ""), value: pairingStateLabel)
                        HStack {
                            Spacer()
                            Button(NSLocalizedString("生成新配对码并吊销旧码…", comment: "")) {
                                let code = IOSSyncPairingStore.generatePairingCode()
                                if IOSSyncPairingStore.saveCode(code) {
                                    pairingCodeJustGenerated = code
                                    showPairingAlert = true
                                } else {
                                    shortcutExportAlertTitle = NSLocalizedString("无法保存配对码", comment: "")
                                    shortcutExportAlertMessage = NSLocalizedString("钥匙串写入失败，请稍后重试；未成功写入时旧配对码仍然有效。", comment: "")
                                    showShortcutExportAlert = true
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                        .padding(.vertical, 10)
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("快捷指令", comment: "")) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(NSLocalizedString("生成配对码后，用 iPhone 相机扫二维码并在 Safari 打开链接安装；安装过程中会提示输入配对码一次。也可将本页导出的已签名文件隔空投送到手机。", comment: "iOS sync steps"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .padding(.horizontal, 16)
                                .padding(.top, 8)

                            if let w = service.shortcutSigningWarning {
                                Text(w)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.orange)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16)
                            }

                            HStack(alignment: .center, spacing: 12) {
                                Button(NSLocalizedString("显示二维码", comment: "")) {
                                    showQRSheet = true
                                }
                                .disabled(!service.isListening || service.activePorts.isEmpty)

                                Button(NSLocalizedString("保存已签名快捷指令…", comment: "")) {
                                    presentSaveSignedShortcut()
                                }
                                .disabled(isPreparingSignedShortcutExport)

                                if isPreparingSignedShortcutExport {
                                    ProgressView()
                                        .controlSize(.small)
                                        .frame(width: 16, height: 16)
                                    Text(NSLocalizedString("正在准备快捷指令…", comment: "iOS sync signed shortcut export in progress"))
                                        .font(.system(size: 12))
                                        .foregroundStyle(SettingsColors.textSecondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 12)
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("故障排查", comment: "")) {
                        SettingsRow(
                            icon: "wifi.exclamationmark",
                            iconColor: .orange,
                            title: NSLocalizedString("网络", comment: ""),
                            subtitle: NSLocalizedString("iPhone 与 Mac 需在同一局域网；若 Mac IP 变化请重新显示二维码安装快捷指令。若端口均被占用，检查本机安全软件或释放 38191–38194。若上传提示「暂不支持多个文件同步」，请一次只复制单个文件。", comment: "iOS sync troubleshooting network"),
                            showDivider: true
                        ) { EmptyView() }
                        SettingsRow(
                            icon: "iphone.and.arrow.forward",
                            iconColor: .orange,
                            title: NSLocalizedString("无法导入快捷指令", comment: ""),
                            subtitle: NSLocalizedString("iOS 不接受未签名文件。请用相机扫二维码在 Safari 中下载，或使用本页「保存已签名快捷指令」后用隔空投送；勿直接打开仓库里的范例文件。", comment: ""),
                            showDivider: false
                        ) { EmptyView() }
                    }
                }
            }
        }
        .onAppear {
            Task { await service.refreshPrimaryHostFromNetwork() }
        }
        .onReceive(Timer.publish(every: 12, on: .main, in: .common).autoconnect()) { _ in
            Task { await IOSSyncService.shared.refreshPrimaryHostFromNetwork() }
        }
        .onChange(of: showQRSheet) { _, isPresented in
            if isPresented {
                prepareDownloadAndQR()
            }
        }
        .alert(shortcutExportAlertTitle, isPresented: $showShortcutExportAlert) {
            Button(NSLocalizedString("好的", comment: ""), role: .cancel) {}
        } message: {
            Text(shortcutExportAlertMessage)
        }
        .alert(NSLocalizedString("新配对码（仅本次可见）", comment: ""), isPresented: $showPairingAlert) {
            Button(NSLocalizedString("复制", comment: "")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(pairingCodeJustGenerated, forType: .string)
            }
            Button(NSLocalizedString("好的", comment: ""), role: .cancel) {
                pairingCodeJustGenerated = ""
            }
        } message: {
            Text(
                NSLocalizedString("请立即保存并填入 iPhone 快捷指令中的「配对码」操作。关闭此窗口后无法再次查看原文。", comment: "")
                + "\n\n" + pairingCodeJustGenerated
            )
        }
        .sheet(isPresented: $showQRSheet) {
            VStack(spacing: 16) {
                Text(NSLocalizedString("用 iPhone 相机扫描", comment: ""))
                    .font(.headline)
                if let msg = qrHostUnavailableMessage {
                    Text(msg)
                        .font(.system(size: 13))
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                } else if let img = qrImage {
                    Image(nsImage: img)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 220, height: 220)
                }
                if qrHostUnavailableMessage == nil {
                    Text(downloadURLForQR)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Button(NSLocalizedString("关闭", comment: "")) { showQRSheet = false }
            }
            .padding(24)
            .frame(minWidth: 320)
        }
    }

    private func statusRow(title: String, value: String, showDivider: Bool = true) -> some View {
        SettingsRow(title: title, showDivider: showDivider) {
            Text(value)
                .font(.system(size: SettingsMetrics.titleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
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
