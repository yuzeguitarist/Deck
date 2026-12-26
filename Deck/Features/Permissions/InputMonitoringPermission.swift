// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// The permission to take the keys of Deck's shortcuts while another app is in front. A running process can get an old answer
/// about it, so only a tap for keys tells.
@MainActor
enum InputMonitoringPermission {
    /// macOS last refused a tap for keys although Deck may control other apps.
    private(set) static var isMissing = false
    private static var hasExplainedInUse = false
    private static var isAsking = false

    #if DEBUG
    static func showMissing() { isMissing = true }
    #endif

    static func tapWorks() {
        isMissing = false
        if DeckUserDefaults.hasOfferedInputMonitoring { DeckUserDefaults.hasOfferedInputMonitoring = false }
    }

    /// - Parameter isInUse: The person is using a feature that needs the keys. Otherwise only its modifiers were pressed, which
    ///   happens in any app, and Deck speaks up once.
    static func tapFailed(isInUse: Bool) {
        isMissing = AccessibilityPermission.isGranted
        guard isMissing, !isAsking, isInUse ? !hasExplainedInUse : !DeckUserDefaults.hasOfferedInputMonitoring else { return }
        log.warn("Input Monitoring permission is missing; Deck shortcuts cannot intercept keys")
        hasExplainedInUse = hasExplainedInUse || isInUse
        DeckUserDefaults.hasOfferedInputMonitoring = true
        isAsking = true
        // An alert that a block of the main queue shows would hold up the queue.
        RunLoop.main.perform { MainActor.assumeIsolated { ask() } }
    }

    static var listName: String {
        NSLocalizedString("输入监控", comment: "Name of the Input Monitoring list in System Settings › Privacy & Security")
    }

    /// Removes the entry that stands in the way. Up to macOS 26 the permission to control apps is enough then. Otherwise the list
    /// gets a new entry, and only its switch is left to turn on.
    static func allow() async {
        // The person may have turned it on while the alert was open.
        if isMissing {
            await PermissionEntry.remove(from: .inputMonitoring)
            if await PermissionEntry.askForInputMonitoring() { return tapWorks() }
        }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") else { return }
        NSWorkspace.shared.open(url)
    }

    private static func ask() {
        defer { isAsking = false }
        #if DEBUG
        if MemOptIsolation.isActive { return }
        #endif

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("允许 Deck 识别快捷键", comment: "Input Monitoring permission: alert title")
        alert.informativeText = NSLocalizedString(
            "队列粘贴、粘贴栈、以键入方式粘贴和光标助手需要这项权限来识别按键。授予后请再按一次快捷键；如果仍未生效，请重新打开 Deck。",
            comment: "Input Monitoring permission: why Deck needs it and what to do after granting it"
        ) + "\n\n" + String(
            format: NSLocalizedString(
                "如果随后打开“系统设置”，请在“%@”中打开 Deck 的开关。",
                comment: "Input Monitoring permission: what is left to do if System Settings opens; the name of the list"
            ),
            listName
        )
        alert.addButton(withTitle: NSLocalizedString("继续", comment: "Continue"))
        alert.addButton(withTitle: NSLocalizedString("稍后设置", comment: "Set later"))
        if alert.runModal() == .alertFirstButtonReturn {
            Task { await allow() }
        }
    }
}
