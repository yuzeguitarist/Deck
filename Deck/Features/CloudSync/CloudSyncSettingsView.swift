// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import SwiftUI

struct CloudSyncSettingsView: View {
    @State private var service = CloudSyncService.shared
    /// Set while the person chooses who gets the new key.
    @State private var isChoosingDevices = Self.isShowingKeyGuests
    @State private var isAskingForAutomatic = false
    @State private var modeFailure: String?

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .cloudSync,
                subtitle: NSLocalizedString("在你的设备之间同步剪贴板历史和标签", comment: "iCloud sync: what it does")
            )

            if CloudSyncService.usesICloud || service.isCloudOn {
                cloudSection
                if isChoosingDevices {
                    KeyGuestsSection { isChoosingDevices = false } change: { change(to: .pairedOnly, for: $0) }
                }
            }
            NearbySyncSettingsSection()
            PhoneAppSettingsSection()
            if service.isOn {
                SyncDevicesSettingsSection()
                RemoteAISettingsSection()
            }
        }
        .alert(NSLocalizedString("自动共享加密密钥？", comment: "iCloud sync: title before the key goes into iCloud Keychain"), isPresented: $isAskingForAutomatic) {
            Button(NSLocalizedString("更改", comment: "Change button")) { change(to: .automatic) }
            Button(NSLocalizedString("取消", comment: "Cancel"), role: .cancel) {}
        } message: {
            Text(NSLocalizedString("密钥会储存到 iCloud 钥匙串。登录你的 Apple 账户的设备会自动获得密钥。", comment: "iCloud sync: what happens when the key goes into iCloud Keychain"))
        }
        .alert(
            NSLocalizedString("无法更改加密密钥", comment: "iCloud sync: the key could not be changed"),
            isPresented: Binding { modeFailure != nil } set: { if !$0 { modeFailure = nil } }
        ) {
            Button(NSLocalizedString("好", comment: "OK")) {}
        } message: {
            Text(modeFailure ?? "")
        }
    }

    @ViewBuilder private var cloudSection: some View {
        let showsMode = service.isCloudOn && service.isNearbyOn && service.mode != nil
        SettingsSection(
            footer: NSLocalizedString(
                "记录和标签在上传前加密，只有你的设备可以解密。标记为临时或敏感的记录仅保存在此 Mac 上。",
                comment: "iCloud sync: what is encrypted and what stays on the Mac")
        ) {
            SettingsToggleRow(
                title: NSLocalizedString("iCloud 同步", comment: "iCloud sync"),
                isOn: Binding { service.isCloudOn } set: { service.setCloudOn($0) },
                showDivider: service.isCloudOn
            )
            if service.isCloudOn {
                let details = service.status.uploadDetails(originals: service.remainingOriginals)
                SettingsRow(
                    title: NSLocalizedString("状态", comment: "iCloud sync: status"),
                    subtitle: details,
                    showDivider: showsMode
                ) {
                    SettingsStatusLabel(state: service.status.labelState, text: service.status.summary)
                        .fixedSize(horizontal: details != nil, vertical: false)
                }
            }
            if showsMode {
                SettingsPickerRow(
                    title: NSLocalizedString("共享加密密钥", comment: "iCloud sync: how devices get the key"),
                    subtitle: service.mode == .pairedOnly
                        ? NSLocalizedString("密钥仅在你的设备之间直接传输", comment: "iCloud sync: the key goes only from device to device")
                        : NSLocalizedString("通过 iCloud 钥匙串", comment: "iCloud sync: the key goes through iCloud Keychain"),
                    selection: Binding { service.mode ?? .automatic } set: { ask(for: $0) },
                    options: [
                        (VaultMode.automatic, NSLocalizedString("自动（共享密钥）", comment: "iCloud sync: devices get the key automatically")),
                        (VaultMode.pairedOnly, NSLocalizedString("仅通过配对", comment: "iCloud sync: devices get the key only by pairing"))
                    ],
                    showDivider: false
                )
                .disabled(service.isChangingMode || !service.status.isOpen)
            }
        }
        if service.isCloudOn, case .problem(let problem) = service.status {
            SettingsBanner(.warning, message: problem.advice) {
                if problem.isSolvedInSystemSettings {
                    Button(NSLocalizedString("打开系统设置", comment: "Open System Settings"), action: openAccountSettings)
                        .buttonStyle(SettingsButtonStyle())
                }
            }
        }
    }

    private func ask(for mode: VaultMode) {
        guard mode != service.mode else { return isChoosingDevices = false }
        if mode == .pairedOnly { isChoosingDevices = true } else { isAskingForAutomatic = true }
    }

    private func change(to mode: VaultMode, for devices: Set<String> = []) {
        isChoosingDevices = false
        Task {
            do {
                try await service.setMode(mode, for: devices)
            } catch {
                modeFailure = NSLocalizedString("连接到互联网，然后重试。", comment: "iCloud sync: why the key could not be changed")
            }
        }
    }

    private func openAccountSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings") else { return }
        NSWorkspace.shared.open(url)
    }

    #if DEBUG
    private static var isShowingKeyGuests: Bool { CloudSyncService.shared.shownKeyGuests != nil }
    #else
    private static let isShowingKeyGuests = false
    #endif
}

/// Who gets the new key of iCloud without scanning a code. Only devices that this Mac has met can get it from
/// this Mac, and none without nearby sync. What the section shows is asked once, and again when nearby sync is
/// switched. Until the answer is there, the key cannot be made.
private struct KeyGuestsSection: View {
    let cancel: () -> Void
    let change: (Set<String>) -> Void
    @State private var service = CloudSyncService.shared
    @State private var left: Set<String> = []
    /// Nil until this Mac has said who can get the key.
    @State private var choice: Choice?

    private struct Choice {
        let others: [DeviceProfile]
        let guests: Set<String>
        let isNearbyOn: Bool

        var listed: [DeviceProfile] { others.filter { guests.contains($0.id) } }

        /// The devices that will need a code, when those in `left` are switched off.
        func needingCode(_ left: Set<String>) -> [DeviceProfile] { others.filter { !guests.contains($0.id) || left.contains($0.id) } }
    }

    var body: some View {
        // Until this Mac has said who can get the key, the section is as when somebody can.
        let isChoosing = choice.map { $0.isNearbyOn && !$0.listed.isEmpty } ?? true
        SettingsSection(
            isChoosing ? NSLocalizedString("选择获得新密钥的设备", comment: "iCloud sync: who gets the new key") : nil,
            footer: isChoosing
                ? NSLocalizedString(
                    "Deck 会创建新密钥，并重新加密 iCloud 中的所有内容。所选设备需在 90 天内靠近此 Mac 一次。其他设备需要重新扫描二维码。如果你丢失了所有拥有密钥的设备，iCloud 中的内容将无法读取。",
                    comment: "iCloud sync: what a new key means")
                : NSLocalizedString(
                    "Deck 会创建新密钥，并重新加密 iCloud 中的所有内容。如果你丢失了所有拥有密钥的设备，iCloud 中的内容将无法读取。",
                    comment: "iCloud sync: what a new key means when no device gets it without a code")
        ) {
            if let choice {
                if choice.isNearbyOn {
                    ForEach(choice.listed) { device in
                        SettingsToggleRow(
                            title: device.name,
                            isOn: Binding { !left.contains(device.id) } set: { if $0 { left.remove(device.id) } else { left.insert(device.id) } }
                        )
                    }
                    let needingCode = choice.needingCode(left)
                    if !needingCode.isEmpty {
                        SettingsRow(title: String(
                            format: NSLocalizedString("%@需要扫描二维码。", comment: "iCloud sync: devices that will need a code; names of devices"),
                            needingCode.map { String(format: NSLocalizedString("“%@”", comment: "The name of a device in a sentence"), $0.name) }
                                .formatted(.list(type: .and))))
                    }
                } else if !choice.others.isEmpty {
                    SettingsRow(
                        title: NSLocalizedString("与附近的设备同步已关闭", comment: "iCloud sync: nearby sync is off while the person chooses who gets the new key"),
                        subtitle: NSLocalizedString("其他设备都需要扫描二维码。", comment: "iCloud sync: without nearby sync no device gets the new key")
                    ) {
                        Button(NSLocalizedString("启用", comment: "Button that turns a feature on")) { service.setNearbyOn(true) }
                            .buttonStyle(SettingsButtonStyle())
                    }
                }
            }
            SettingsRow(title: NSLocalizedString("仅通过配对", comment: "iCloud sync: devices get the key only by pairing"), showDivider: false) {
                HStack(spacing: 8) {
                    Button(NSLocalizedString("取消", comment: "Cancel"), action: cancel)
                        .buttonStyle(SettingsButtonStyle())
                    // Only once it is known who gets the key, and sync has opened again after nearby sync was switched.
                    if let choice, service.status != .starting {
                        Button(NSLocalizedString("创建新密钥", comment: "iCloud sync: button that makes a new key")) {
                            change(choice.guests.subtracting(left))
                        }
                        .buttonStyle(SettingsButtonStyle(role: .primary))
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
        }
        .task(id: service.isNearbyOn) {
            choice = nil
            let others = service.devices.filter { $0.id != service.thisDevice }
            let isNearbyOn = service.isNearbyOn
            let guests = isNearbyOn ? await service.keyGuests(among: Set(others.map(\.id))) : []
            choice = Choice(others: others, guests: guests, isNearbyOn: isNearbyOn)
        }
    }
}

extension CloudStatus {
    /// Whether this Mac has the key and knows what is in iCloud.
    fileprivate var isOpen: Bool {
        switch self {
        case .sending, .queued, .upToDate: true
        case .off, .starting, .resealing, .problem: false
        }
    }
}

extension CloudStatus {
    var labelState: SettingsStatusLabel.State {
        switch self {
        case .off: .off
        case .starting, .resealing: .working
        case .sending, .queued: isWaitingForNetwork ? .off : .working
        case .upToDate: .on
        case .problem: .warning
        }
    }

    fileprivate var summary: String {
        switch self {
        case .off: NSLocalizedString("已关闭", comment: "iCloud sync status: off")
        case .starting: NSLocalizedString("正在连接…", comment: "Connecting...")
        case .sending, .queued:
            isWaitingForNetwork
                ? NSLocalizedString("等待上传", comment: "iCloud sync status: upload deferred")
                : NSLocalizedString("正在上传…", comment: "iCloud sync status: uploading")
        case .resealing: NSLocalizedString("正在使用新密钥重新加密…", comment: "iCloud sync status: sealing everything with a new key")
        case .upToDate(let date):
            String(
                format: NSLocalizedString("上次同步：%@", comment: "iCloud sync status: up to date since"),
                date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .numeric, time: .shortened))
        case .problem(.noAccount): NSLocalizedString("未登录 iCloud", comment: "iCloud sync status: no account")
        case .problem(.restricted): NSLocalizedString("iCloud 受到限制", comment: "iCloud sync status: restricted")
        case .problem(.waitingForKey): NSLocalizedString("正在等待加密密钥", comment: "iCloud sync status: waiting for the key")
        case .problem(.needsPairing): NSLocalizedString("需要配对", comment: "iCloud sync status: the key comes only from another device")
        case .problem(.claimChanged): NSLocalizedString("iCloud 中的密钥已被替换", comment: "iCloud sync status: somebody replaced the key")
        case .problem(.storageFull), .problem(.waitingForRoom):
            NSLocalizedString("iCloud 储存空间已满", comment: "iCloud sync status: storage full")
        case .problem(.offline): NSLocalizedString("未连接到互联网", comment: "iCloud sync status: offline")
        case .problem(.unavailable): NSLocalizedString("iCloud 暂时不可用", comment: "iCloud sync status: unavailable")
        case .problem(.accountChanged): NSLocalizedString("Apple 账户已更改", comment: "iCloud sync status: another account")
        case .problem(.dataDeleted): NSLocalizedString("iCloud 中的数据已删除", comment: "iCloud sync status: data deleted")
        }
    }

    func uploadDetails(originals: Int) -> String? {
        if case .queued = self {
            return NSLocalizedString("附近设备已收到这些条目。为节省流量，稍后将上传到 iCloud。", comment: "iCloud upload queued briefly after direct delivery")
        }
        guard case .sending(let documents, let bytes, let waiting) = self else { return nil }
        var details: [String] = []
        if documents > 0 {
            details.append(String(
                format: NSLocalizedString("待上传变更：%@", comment: "iCloud sync: pending record changes"),
                documents.formatted()))
        }
        if bytes + waiting > 0 {
            details.append(String(
                format: NSLocalizedString("待上传原件：%@（%@）", comment: "iCloud sync: remaining originals and bytes, including deferred uploads"),
                originals.formatted(), Int64(bytes + waiting).formatted(.byteCount(style: .file))))
        }
        if waiting > 0 {
            details.append(String(
                format: NSLocalizedString("低数据模式下暂缓上传 %@", comment: "iCloud sync: bytes deferred in Low Data Mode"),
                Int64(waiting).formatted(.byteCount(style: .file))))
        }
        return details.joined(separator: "\n")
    }
}

extension CloudStatus.Problem {
    fileprivate var advice: String {
        switch self {
        case .noAccount: NSLocalizedString("在系统设置中登录 Apple 账户以使用 iCloud 同步。", comment: "iCloud sync advice: no account")
        case .restricted: NSLocalizedString("屏幕使用时间或描述文件不允许使用 iCloud。", comment: "iCloud sync advice: restricted")
        case .waitingForKey:
            NSLocalizedString("密钥由你的另一台设备创建，通过 iCloud 钥匙串传到此 Mac。在两台设备上打开 iCloud 钥匙串。", comment: "iCloud sync advice: waiting for the key")
        case .needsPairing:
            NSLocalizedString("你选择了仅通过配对共享加密密钥。让此 Mac 靠近拥有密钥的设备，或在该设备上显示配对码，然后在此 Mac 上打开其链接。", comment: "iCloud sync advice: the key comes only from another device")
        case .claimChanged:
            NSLocalizedString("iCloud 中的加密密钥被替换，而此 Mac 无法确认是由你的设备进行的。Deck 已停止上传，此 Mac 上的历史未受影响。请检查登录你的 Apple 账户的设备，然后关闭 iCloud 同步并重新打开。", comment: "iCloud sync advice: somebody replaced the key")
        case .storageFull, .waitingForRoom:
            NSLocalizedString("新记录仅保存在此 Mac 上。在系统设置中管理 iCloud 储存空间。", comment: "iCloud sync advice: storage full")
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
        case .noAccount, .waitingForKey, .storageFull, .waitingForRoom: true
        case .needsPairing, .claimChanged, .restricted, .offline, .unavailable, .accountChanged, .dataDeleted: false
        }
    }
}
