// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import IOKit.hid

/// The permission to notice Deck's keyboard shortcuts while another app is in front.
@MainActor
enum InputMonitoringPermission {
    private static var isAsking = false
    private static var policy = InputMonitoringPermissionPolicy()

    private static var isAllowing = false
    private static var hasRemovedEntry = false
    private static var wasRefused = false

    /// macOS last refused to tell Deck the keys, although Deck may control other apps.
    static var isMissing: Bool { wasRefused && authorizationStatus != .granted }

    #if DEBUG
    private nonisolated(unsafe) static var isolatedStatus: InputMonitoringAuthorizationStatus?

    /// Stands in for macOS after it refused a tap in an isolated run.
    static func showRefused(with status: InputMonitoringAuthorizationStatus) {
        isolatedStatus = status
        wasRefused = true
    }
    #endif

    nonisolated static var authorizationStatus: InputMonitoringAuthorizationStatus {
        #if DEBUG
        if let isolatedStatus { return isolatedStatus }
        #endif
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted:
            return .granted
        case kIOHIDAccessTypeDenied:
            return .denied
        default:
            return .unknown
        }
    }

    /// Whether a tap for keys can work. A vain attempt does harm up to macOS 26: a system prompt appears, and macOS notes a
    /// refusal that still counts once the person allows Deck to control apps.
    static func mayAllowTap(_ options: CGEventTapOptions) -> Bool {
        AccessibilityPermission.isGranted || options == .listenOnly && authorizationStatus == .granted
    }

    /// Up to macOS 26 the permission to control apps includes this one, unless an entry says otherwise.
    private static var comesWithAccessibility: Bool { PastePermission.pane == .accessibility }

    /// Shows the system prompt the first time macOS is asked. The result can be stale in this process;
    /// creating the event tap remains the authoritative check.
    private nonisolated static func requestAccess() -> Bool {
        CGRequestListenEventAccess()
    }

    /// macOS refused an event tap for keys. Asks for the permission if that can help.
    ///
    /// - Returns: Whether macOS is asking the person now.
    static func tapFailed(isInUse: Bool) -> Bool {
        let status = authorizationStatus
        let mayControlApps = AccessibilityPermission.isGranted
        wasRefused = mayControlApps && status != .granted
        let action = policy.keyDownTapCreationFailed(
            accessibilityGranted: mayControlApps,
            authorizationStatus: status,
            systemPrompts: PastePermission.pane == .accessibility,
            isInUse: isInUse,
            hasOfferedBefore: DeckUserDefaults.hasOfferedInputMonitoring
        )
        switch action {
        case .none:
            return false
        case .requestAccess:
            log.info("Requesting Input Monitoring permission for Deck shortcuts")
            DispatchQueue.main.async { _ = requestAccess() }
            return true
        case .offerSettings:
            log.warn("Input Monitoring permission is missing; Deck shortcuts cannot intercept keys")
            DeckUserDefaults.hasOfferedInputMonitoring = true
            guard !isAsking else { return false }
            isAsking = true
            // An alert that a block of the main queue shows would hold up the queue.
            RunLoop.main.perform { MainActor.assumeIsolated { ask() } }
            return false
        }
    }

    static func tapWorks() {
        wasRefused = false
        if DeckUserDefaults.hasOfferedInputMonitoring { DeckUserDefaults.hasOfferedInputMonitoring = false }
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

    /// The button for `allow()` where that needs no visit to System Settings.
    static var allowTitle: String? {
        comesWithAccessibility ? NSLocalizedString("启用", comment: "Input Monitoring permission: button that turns it on at once") : nil
    }

    /// Removes an entry that stands in the way. If that is not enough, opens the list with a fresh entry for Deck, so that only
    /// its switch is left to turn on.
    static func allow() async {
        guard !isAllowing,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") else { return }
        isAllowing = true
        defer { isAllowing = false }
        // The person may have allowed Deck while the alert was open.
        if isMissing {
            // The answer can be out of date, so a second visit must not remove what the person has allowed since the first.
            if !hasRemovedEntry { hasRemovedEntry = await PermissionEntry.remove(from: .inputMonitoring) }
            if await PermissionEntry.askForInputMonitoring() { return tapWorks() }
        }
        NSWorkspace.shared.open(url)
    }

    /// Leads the person to the permission when the system prompt does not appear.
    private static func ask() {
        defer { isAsking = false }
        #if DEBUG
        if MemOptIsolation.isActive { return }
        #endif

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("允许 Deck 识别快捷键", comment: "Input Monitoring permission: alert title")
        let steps = comesWithAccessibility ? "" : instruction + "\n\n" + NSLocalizedString(
            "如果 Deck 不在列表中，请点按“＋”添加。如果 Deck 已在列表中且开关已打开，请将其移除，然后重新添加。",
            comment: "Input Monitoring permission: Deck is not listed, or listed without effect after an update"
        ) + "\n\n"
        alert.informativeText = steps + NSLocalizedString(
            "队列粘贴、粘贴栈、以键入方式粘贴和光标助手需要这项权限来识别按键。授予后请再按一次快捷键；如果仍未生效，请重新打开 Deck。",
            comment: "Input Monitoring permission: why Deck needs it and what to do after granting it"
        )
        alert.addButton(withTitle: allowTitle ?? NSLocalizedString("打开系统设置", comment: "Open System Settings"))
        alert.addButton(withTitle: NSLocalizedString("稍后设置", comment: "Set later"))
        if alert.runModal() == .alertFirstButtonReturn {
            Task { await allow() }
        }
    }
}
