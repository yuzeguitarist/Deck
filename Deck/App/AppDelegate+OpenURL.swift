// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import DeckSync

extension AppDelegate {
    func handleOpenURL(_ url: URL) {
        if url.scheme == "deck" {
            handleDeckURL(url)
            return
        }

        if url.pathExtension == "deckrule" {
            handleDeckRuleFile(url)
        }
    }

    private func handleDeckURL(_ url: URL) {
        if PluginStoreDeepLinkInstaller.shared.handleIfNeeded(url) {
            return
        }

        if handleDeckBridgeDeepLink(url) {
            return
        }

        if PairingCode.isCode(url.absoluteString) {
            join(url.absoluteString)
            return
        }

        guard url.host == "install-rule" else {
            log.warn("Unknown deck:// URL: \(url)")
            return
        }

        guard let rules = SmartRuleService.shared.parseShareURL(url) else {
            showAlert(
                title: NSLocalizedString("无法导入规则", comment: "Smart rule import failed alert title"),
                message: NSLocalizedString("链接格式无效或已损坏。", comment: "Smart rule link is invalid"),
                style: .warning
            )
            return
        }

        let confirmation = SmartRuleService.shared.importConfirmationDetails(for: rules)
        let message = String(
            format: NSLocalizedString("要导入以下规则吗？\n\n%@", comment: "Smart rule import confirmation, followed by the rule names"),
            confirmation.message
        )

        let alert = NSAlert()
        alert.alertStyle = confirmation.hasHighRiskAction ? .warning : .informational
        alert.messageText = NSLocalizedString("导入智能规则", comment: "Smart rule import alert title")
        alert.informativeText = message
        alert.addButton(withTitle: NSLocalizedString("导入", comment: "Import button"))
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "Cancel button"))

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            SmartRuleService.shared.addImportedRules(rules)
            showAlert(
                title: NSLocalizedString("导入成功", comment: "Import succeeded alert title"),
                message: String.localizedStringWithFormat(NSLocalizedString("已导入 %d 条规则。", comment: "Smart rules imported"), rules.count),
                style: .informational
            )
        }
    }

    /// Another device shows a code, and the person has opened its link on this Mac. Any page can open such a
    /// link, so they have to agree first.
    private func join(_ text: String) {
        let title = NSLocalizedString("无法添加设备", comment: "Pairing link: failed")
        let code: PairingCode
        do {
            code = try PairingCode(text)
        } catch {
            return showAlert(title: title, message: error.advice, style: .warning)
        }
        Task { @MainActor in
            let alreadyPaired = await CloudSyncService.shared.hasNearbyPairing()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = alreadyPaired
                ? NSLocalizedString("替换当前附近配对？", comment: "Nearby sync: alert title before replacing an existing pairing")
                : NSLocalizedString("与显示此配对码的设备同步？", comment: "Pairing link: title")
            alert.informativeText = alreadyPaired
                ? String(
                    localized: "此 Mac 已与其他附近设备配对。打开新配对链接会替换当前配对密钥，导致仅通过附近同步的现有设备断开连接。若要将新设备加入现有设备组，请在此 Mac 上点按“\(NearbySyncSettingsSection.showCodeTitle)”，并在新设备上扫描或打开链接。仅当配对码显示在你自己的设备上时才继续。",
                    comment: "Pairing link: warning when already paired. The placeholder is the Show Code button title."
                )
                : NSLocalizedString(
                    "剪贴板历史和标签会与该设备同步，并打开“与附近的设备同步”。仅当配对码显示在你自己的设备上时才继续。",
                    comment: "Pairing link: what happens"
                )
            alert.addButton(withTitle: NSLocalizedString("取消", comment: "Cancel button"))
            alert.addButton(withTitle: alreadyPaired
                ? NSLocalizedString("替换配对", comment: "Nearby sync: confirm replacing the existing pairing")
                : NSLocalizedString("同步", comment: "Settings tab: Sync"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            do {
                try await CloudSyncService.shared.join(code)
                SettingsWindowController.shared.showWindow(selecting: .cloudSync)
            } catch {
                showAlert(title: title, message: (error as? PairingError ?? .notFound).advice, style: .warning)
            }
        }
    }

    /// `deck://panel/toggle` · `deck://paste?index=1` (same behavior as the CLI Bridge HTTP API; see `Resources/CLI_BRIDGE.md`)
    private func handleDeckBridgeDeepLink(_ url: URL) -> Bool {
        guard url.scheme == "deck" else { return false }

        let host = url.host?.lowercased() ?? ""
        let path = url.path.trimmingCharacters(in: .whitespaces)

        if host == "panel" {
            let isToggle = path == "/toggle" || path == "/toggle/"
            guard isToggle else { return false }
            DeckCLIBridgeActions.togglePanel()
            return true
        }

        if host == "paste" {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let queryItems = comps?.queryItems ?? []
            var queryValues: [String: String?] = [:]
            var seenQueryNames = Set<String>()
            queryValues.reserveCapacity(queryItems.count)
            seenQueryNames.reserveCapacity(queryItems.count)
            for item in queryItems {
                let key = item.name.lowercased()
                guard seenQueryNames.insert(key).inserted else { continue }
                queryValues.updateValue(item.value, forKey: key)
            }
            func first(_ name: String) -> String? {
                guard let value = queryValues[name.lowercased()] else { return nil }
                return value
            }
            guard let indexStr = first("index") ?? first("n"), let index = Int(indexStr), (1...9).contains(index) else {
                log.warn("deck://paste missing index=1...9: \(url)")
                return true
            }

            let asPlainText = (first("asPlainText")).flatMap { parseDeckBridgeBool($0) } ?? false
            let pasteboardOnly = (first("pasteboardOnly")).flatMap { parseDeckBridgeBool($0) } ?? false
            let targetBundleId: String? = {
                guard let t = first("targetBundleId")?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
                return t
            }()
            let selectedItemId: Int64? = (first("selectedItemId")).flatMap { Int64($0) }
            // A deck:// URL does not reliably identify the app that invoked it. Without an
            // explicit targetBundleId, keep the action safe and deterministic: authenticate,
            // copy the resolved item to the pasteboard, and never jump to a stale preApp.
            let shouldPasteboardOnly = pasteboardOnly || targetBundleId == nil

            // Always require fresh authentication (bypassing the 5-minute auth cache) and name the
            // target app so an untrusted web page cannot ride on cached auth to inject paste (D14).
            let authReason: String
            if let targetBundleId, !shouldPasteboardOnly {
                authReason = String(
                    format: NSLocalizedString(
                        "验证身份以允许 deck:// 链接粘贴剪贴板内容到 %@",
                        comment: "deck deep link paste authentication reason with target app"
                    ),
                    targetBundleId
                )
            } else {
                authReason = NSLocalizedString(
                    "验证身份以允许 deck:// 链接粘贴剪贴板内容",
                    comment: "deck deep link paste authentication reason"
                )
            }

            Task { @MainActor in
                _ = await DeckCLIBridgeActions.quickPaste(
                    index: index,
                    selectedItemId: selectedItemId,
                    asPlainText: asPlainText,
                    pasteboardOnly: shouldPasteboardOnly,
                    targetBundleId: targetBundleId,
                    requiresAuthentication: true,
                    allowCachedAuthentication: false,
                    authenticationReason: authReason
                )
            }
            return true
        }

        return false
    }

    private func parseDeckBridgeBool(_ raw: String) -> Bool? {
        switch raw.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return nil
        }
    }

    private func handleDeckRuleFile(_ url: URL) {
        do {
            let rules = try SmartRuleService.shared.importRules(from: url)

            let confirmation = SmartRuleService.shared.importConfirmationDetails(for: rules)
            let message = String(
                format: NSLocalizedString("要导入以下规则吗？\n\n%@", comment: "Smart rule import confirmation, followed by the rule names"),
                confirmation.message
            )

            let alert = NSAlert()
            alert.alertStyle = confirmation.hasHighRiskAction ? .warning : .informational
            alert.messageText = NSLocalizedString("导入智能规则", comment: "Smart rule import alert title")
            alert.informativeText = message
            alert.addButton(withTitle: NSLocalizedString("导入", comment: "Import button"))
            alert.addButton(withTitle: NSLocalizedString("取消", comment: "Cancel button"))

            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                SmartRuleService.shared.addImportedRules(rules)
                showAlert(
                    title: NSLocalizedString("导入成功", comment: "Import succeeded alert title"),
                    message: String.localizedStringWithFormat(NSLocalizedString("已导入 %d 条规则。", comment: "Smart rules imported"), rules.count),
                    style: .informational
                )
            }
        } catch {
            showAlert(
                title: NSLocalizedString("导入失败", comment: "Import failed alert title"),
                message: String(format: NSLocalizedString("无法读取规则文件：%@", comment: "Smart rule file could not be read"), error.localizedDescription),
                style: .warning
            )
        }
    }

    private func showAlert(title: String, message: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: NSLocalizedString("确定", comment: "OK button"))
        alert.runModal()
    }
}
