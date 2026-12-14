// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// The permission to paste into other apps and to see what is at the text cursor.
@MainActor
enum AccessibilityPermission {
    static var isGranted: Bool { AXIsProcessTrusted() }

    /// The list in System Settings that Deck has to be in. macOS 27 gave it another name.
    static var listName: String {
        if #available(macOS 27.0, *) {
            return NSLocalizedString("设备控制和数据访问", comment: "Name of the list in System Settings › Privacy & Security, macOS 27 and later")
        }
        return NSLocalizedString("辅助功能", comment: "Name of the list in System Settings › Privacy & Security, up to macOS 26")
    }

    /// What to do to get it, as a sentence.
    static var instruction: String {
        String(
            format: NSLocalizedString("请在“系统设置”的“%@”中允许 Deck。", comment: "Permission: what to do; the name of the list"),
            listName
        )
    }

    /// Where a setting only works with it.
    static var requirement: String {
        String(format: NSLocalizedString("需要“%@”权限", comment: "A setting needs a permission; the name of the list"), listName)
    }

    static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Removes Deck from the list. An entry from a Deck with another signature stays there without any effect, and a new one
    /// cannot replace it.
    @concurrent nonisolated static func forget() async {
        guard let identifier = Bundle.main.bundleIdentifier else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", identifier]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            await log.info("Accessibility permission: removed the old entry, status \(process.terminationStatus)")
        } catch {
            await log.error("Accessibility permission: could not remove the old entry: \(error)")
        }
    }

    /// Asks the person for it, and leads them to it.
    static func ask() {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("允许 Deck 直接粘贴", comment: "Accessibility permission: alert title")
        alert.informativeText = instruction + "\n\n" + NSLocalizedString(
            "如果 Deck 已在列表中且开关已打开，请将其移除，然后重新添加。",
            comment: "Accessibility permission: Deck is listed, but macOS does not recognize it after an update"
        ) + "\n\n" + NSLocalizedString(
            "如果 macOS 另外请求“输入监控”权限，请允许；Deck 用它识别队列粘贴、粘贴栈和以键入方式粘贴的快捷键。",
            comment: "Accessibility permission: Input Monitoring may also be needed for shortcuts"
        )
        alert.addButton(withTitle: NSLocalizedString("打开系统设置", comment: "Open System Settings"))
        alert.addButton(withTitle: NSLocalizedString("稍后设置", comment: "Set later"))
        if alert.runModal() == .alertFirstButtonReturn {
            AccessibilityGuide.shared.start()
        }
    }
}
