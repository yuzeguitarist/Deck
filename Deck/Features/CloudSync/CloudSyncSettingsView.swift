// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import SwiftUI

struct CloudSyncSettingsView: View {
    @State private var service = CloudSyncService.shared

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .cloudSync,
                subtitle: NSLocalizedString("在你的设备之间同步剪贴板历史和标签", comment: "iCloud sync: what it does")
            )

            SettingsSection(
                footer: NSLocalizedString(
                    "记录和标签在上传前加密，只有你的设备可以解密。标记为临时或敏感的记录仅保存在此 Mac 上。",
                    comment: "iCloud sync: what is encrypted and what stays on the Mac")
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("iCloud 同步", comment: "iCloud sync"),
                    isOn: Binding { service.isOn } set: { service.setOn($0) },
                    showDivider: service.isOn
                )
                if service.isOn {
                    SettingsRow(title: NSLocalizedString("状态", comment: "iCloud sync: status"), showDivider: false) {
                        SettingsStatusLabel(state: service.status.labelState, text: service.status.summary)
                    }
                }
            }

            if service.isOn {
                if case .problem(let problem) = service.status {
                    SettingsBanner(.warning, message: problem.advice) {
                        if problem.isSolvedInSystemSettings {
                            Button(NSLocalizedString("打开系统设置", comment: "Open System Settings"), action: openAccountSettings)
                                .buttonStyle(SettingsButtonStyle())
                        }
                    }
                }
                devicesSection
                RemoteAISettingsSection()
            }
        }
    }

    private var devicesSection: some View {
        SettingsSection(NSLocalizedString("设备", comment: "LAN sharing: devices section")) {
            if service.devices.isEmpty {
                SettingsEmptyRow(title: NSLocalizedString("没有设备", comment: "No connected Deck devices"))
            }
            ForEach(service.devices) { device in
                let isThisMac = device.id == service.thisDevice
                let isNearby = service.nearbyDevices.contains(device.id)
                SettingsItemRow(
                    icon: SettingsItemIcon(source: .tile(symbol: device.model.symbol, top: "8E8E93", bottom: "636366")),
                    title: device.name,
                    subtitle: isThisMac
                        ? NSLocalizedString("此 Mac", comment: "Local network")
                        : isNearby ? nil : String(
                            format: NSLocalizedString("上次见到 %@", comment: "Remembered peer last seen"),
                            device.seen.formatted(date: .numeric, time: .shortened)),
                    showDivider: device.id != service.devices.last?.id
                ) {
                    if isNearby, !isThisMac {
                        SettingsStatusLabel(state: .on, text: NSLocalizedString("在附近", comment: "iCloud sync: a device that is connected directly"))
                    }
                }
            }
        }
    }

    private func openAccountSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings") else { return }
        NSWorkspace.shared.open(url)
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

extension CloudStatus {
    fileprivate var labelState: SettingsStatusLabel.State {
        switch self {
        case .off: .off
        case .starting, .sending: .working
        case .upToDate: .on
        case .problem: .warning
        }
    }

    fileprivate var summary: String {
        switch self {
        case .off: NSLocalizedString("已关闭", comment: "iCloud sync status: off")
        case .starting: NSLocalizedString("正在连接…", comment: "Connecting...")
        case .sending: NSLocalizedString("正在上传…", comment: "iCloud sync status: uploading")
        case .upToDate(let date):
            String(
                format: NSLocalizedString("上次同步：%@", comment: "iCloud sync status: up to date since"),
                date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .numeric, time: .shortened))
        case .problem(.noAccount): NSLocalizedString("未登录 iCloud", comment: "iCloud sync status: no account")
        case .problem(.restricted): NSLocalizedString("iCloud 受到限制", comment: "iCloud sync status: restricted")
        case .problem(.waitingForKey): NSLocalizedString("正在等待加密密钥", comment: "iCloud sync status: waiting for the key")
        case .problem(.storageFull): NSLocalizedString("iCloud 储存空间已满", comment: "iCloud sync status: storage full")
        case .problem(.offline): NSLocalizedString("未连接到互联网", comment: "iCloud sync status: offline")
        case .problem(.unavailable): NSLocalizedString("iCloud 暂时不可用", comment: "iCloud sync status: unavailable")
        case .problem(.accountChanged): NSLocalizedString("Apple 账户已更改", comment: "iCloud sync status: another account")
        case .problem(.dataDeleted): NSLocalizedString("iCloud 中的数据已删除", comment: "iCloud sync status: data deleted")
        }
    }
}

extension CloudStatus.Problem {
    fileprivate var advice: String {
        switch self {
        case .noAccount: NSLocalizedString("在系统设置中登录 Apple 账户以使用 iCloud 同步。", comment: "iCloud sync advice: no account")
        case .restricted: NSLocalizedString("屏幕使用时间或描述文件不允许使用 iCloud。", comment: "iCloud sync advice: restricted")
        case .waitingForKey:
            NSLocalizedString("密钥由你的另一台设备创建，通过 iCloud 钥匙串传到此 Mac。在两台设备上打开 iCloud 钥匙串。", comment: "iCloud sync advice: waiting for the key")
        case .storageFull: NSLocalizedString("新记录仅保存在此 Mac 上。在系统设置中管理 iCloud 储存空间。", comment: "iCloud sync advice: storage full")
        case .offline: NSLocalizedString("连接到互联网后，同步会自动继续。", comment: "iCloud sync advice: offline")
        case .unavailable: NSLocalizedString("同步会自动重试。", comment: "iCloud sync advice: unavailable")
        case .accountChanged:
            NSLocalizedString("此 Mac 登录了另一个 Apple 账户，同步已停止。若要与此账户同步，请关闭 iCloud 同步，然后重新打开。", comment: "iCloud sync advice: another account")
        case .dataDeleted:
            NSLocalizedString("Deck 在 iCloud 中的数据已在系统设置中删除，同步已停止。此 Mac 上的历史未受影响。若要继续同步，请关闭 iCloud 同步，然后重新打开。", comment: "iCloud sync advice: data deleted")
        }
    }

    fileprivate var isSolvedInSystemSettings: Bool {
        switch self {
        case .noAccount, .waitingForKey, .storageFull: true
        case .restricted, .offline, .unavailable, .accountChanged, .dataDeleted: false
        }
    }
}
