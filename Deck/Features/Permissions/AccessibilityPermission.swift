// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// The permission to paste into other apps and to see what is at the text cursor.
@MainActor
enum AccessibilityPermission {
    static var isGranted: Bool { PastePermission.current == .granted }

    /// The list in System Settings that Deck has to be in.
    static var listName: String {
        switch PastePermission.pane {
        case .protectionOverride:
            NSLocalizedString("系统与 App 保护覆盖", comment: "Name of the list in System Settings › Privacy & Security, macOS 27.3 and later")
        case .deviceControl:
            NSLocalizedString("设备控制和数据访问", comment: "Name of the list in System Settings › Privacy & Security, macOS 27.0–27.2")
        case .accessibility:
            NSLocalizedString("辅助功能", comment: "Name of the list in System Settings › Privacy & Security, up to macOS 26")
        }
    }

    static var addTitle: String {
        NSLocalizedString("点按列表下方的“＋”", comment: "Accessibility guide: Add button in System Settings")
    }

    static var addDetail: String {
        NSLocalizedString("从“最近请求”或“应用程序”中选取 Deck。", comment: "Accessibility guide: sources for adding Deck")
    }

    static var limitedTitle: String {
        NSLocalizedString("直接粘贴需要模拟按键", comment: "Accessibility guide: access to selected apps may not allow posting the paste shortcut")
    }

    static var limitedDetail: String {
        NSLocalizedString("点按“−”移除 Deck，再点按“＋”添加并选取“覆盖系统保护”，或按 ⌘V 手动粘贴。", comment: "Accessibility guide: change limited access or paste manually")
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
        if PastePermission.pane == .protectionOverride, !AXIsProcessTrusted() {
            // Register the request for “Recently Requested” only when the person opens the guide.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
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
        let limited = PastePermission.current == .limited
        alert.messageText = limited ? limitedTitle : NSLocalizedString("允许 Deck 直接粘贴", comment: "Accessibility permission: alert title")
        let help: String
        if PastePermission.pane == .protectionOverride {
            help = limited ? limitedDetail : addTitle + "\n" + addDetail
        } else {
            help = NSLocalizedString(
                "如果 Deck 已在列表中且开关已打开，请将其移除，然后重新添加。",
                comment: "Accessibility permission: Deck is listed, but macOS does not recognize it after an update"
            )
        }
        alert.informativeText = instruction + "\n\n" + help + "\n\n" + NSLocalizedString(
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
