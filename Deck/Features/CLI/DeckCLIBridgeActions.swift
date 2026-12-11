// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// MainActor actions shared by CLIBridge HTTP and deck:// deep links.

import AppKit
import Foundation

@MainActor
enum DeckCLIBridgeActions {

    static func togglePanel() {
        MainWindowController.shared.toggleWindow()
    }

    /// - Parameters:
    ///   - index: 1...9, same as panel quick-paste badges.
    ///   - selectedItemId: When queue mode + "start from focused card", pass focused card id; otherwise nil.
    ///   - pasteboardOnly: Only write to the pasteboard, no Cmd+V.
    ///   - targetBundleId: If set, activate that app before injecting Cmd+V (when not pasteboardOnly).
    static func quickPaste(
        index: Int,
        selectedItemId: ClipboardItem.ID?,
        asPlainText: Bool,
        pasteboardOnly: Bool,
        targetBundleId: String?,
        requiresAuthentication: Bool? = nil,
        allowCachedAuthentication: Bool = true,
        authenticationReason: String = NSLocalizedString("验证身份以通过 CLI Bridge 粘贴", comment: "CLI Bridge paste auth")
    ) async -> Result<Void, CLIBridgeActionError> {
        let trimmedTargetBundleId = targetBundleId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTargetBundleId: String?
        if let trimmedTargetBundleId, !trimmedTargetBundleId.isEmpty {
            normalizedTargetBundleId = trimmedTargetBundleId
        } else {
            normalizedTargetBundleId = nil
        }

        let implicitTargetApplication: NSRunningApplication? = {
            guard !pasteboardOnly, normalizedTargetBundleId == nil else { return nil }
            let frontmost = NSWorkspace.shared.frontmostApplication
            guard frontmost?.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
            return frontmost
        }()

        if requiresAuthentication ?? DeckUserDefaults.securityModeEnabled {
            let ok = await SecurityService.shared.authenticate(
                reason: authenticationReason,
                allowCached: allowCachedAuthentication
            )
            guard ok else { return .failure(.authenticationRequired) }
        }

        let displayItems = await DeckQuickPasteResolver.displayItemsForQuickPasteResolvingHistory(dataStore: DeckDataStore.shared)
        guard let item = DeckQuickPasteResolver.itemForQuickPasteNumber(
            index,
            displayItems: displayItems,
            selectedItemId: selectedItemId
        ) else {
            return .failure(.indexOutOfRange)
        }

        let targetApplication: NSRunningApplication?
        if !pasteboardOnly, let bundleId = normalizedTargetBundleId {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            if let app = running.first {
                _ = app.activate(options: [.activateAllWindows])
                targetApplication = app
            } else {
                return .failure(.targetAppUnavailable(bundleId))
            }
        } else {
            targetApplication = implicitTargetApplication
        }

        if targetApplication != nil {
            try? await Task.sleep(nanoseconds: 80_000_000)
        }

        DeckViewModel.shared.pasteItemWithoutPresenting(
            item,
            asPlainText: asPlainText,
            pasteboardOnly: pasteboardOnly,
            targetApplication: targetApplication,
            fallbackToPreviousApplication: false
        )
        return .success(())
    }
}

enum CLIBridgeActionError: Error, LocalizedError {
    case authenticationRequired
    case indexOutOfRange
    case targetAppUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .authenticationRequired:
            return "Authentication required"
        case .indexOutOfRange:
            return "No item for this index (1–9)"
        case .targetAppUnavailable(let bundleId):
            return String(
                format: NSLocalizedString("“%@”未打开。请打开后重试。", comment: "CLI Bridge paste error: target app not running"),
                bundleId
            )
        }
    }
}
