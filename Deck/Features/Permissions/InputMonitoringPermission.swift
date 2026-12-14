// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import IOKit.hid

/// The permission to notice Deck's keyboard shortcuts while another app is in front.
@MainActor
enum InputMonitoringPermission {
    private static var isAsking = false

    nonisolated static var authorizationStatus: InputMonitoringAuthorizationStatus {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted:
            return .granted
        case kIOHIDAccessTypeDenied:
            return .denied
        default:
            return .unknown
        }
    }

    /// Shows the system prompt the first time macOS is asked. The result can be stale in this process;
    /// creating the event tap remains the authoritative check.
    nonisolated static func requestAccess() -> Bool {
        CGRequestListenEventAccess()
    }

    static var listName: String {
        NSLocalizedString("输入监控", comment: "Name of the Input Monitoring list in System Settings › Privacy & Security")
    }

    static var instruction: String {
        String(
            format: NSLocalizedString("请在“系统设置”的“%@”中允许 Deck。", comment: "Permission: what to do; the name of the list"),
            listName
        )
    }

    static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Leads the person to the permission when it was already denied and the system prompt can no longer appear.
    static func ask() {
        #if DEBUG
        if MemOptIsolation.isActive { return }
        #endif
        guard !isAsking else { return }
        isAsking = true
        defer { isAsking = false }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("允许 Deck 识别快捷键", comment: "Input Monitoring permission: alert title")
        alert.informativeText = instruction + "\n\n" + NSLocalizedString(
            "队列粘贴、粘贴栈和以键入方式粘贴需要这项权限来识别按键。授予后请再按一次快捷键；如果仍未生效，请重新打开 Deck。",
            comment: "Input Monitoring permission: why Deck needs it and what to do after granting it"
        )
        alert.addButton(withTitle: NSLocalizedString("打开系统设置", comment: "Open System Settings"))
        alert.addButton(withTitle: NSLocalizedString("稍后设置", comment: "Set later"))
        if alert.runModal() == .alertFirstButtonReturn {
            openSettings()
        }
    }
}
