// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Generates the "Deck ↔ iPhone" LAN sync shortcut plist (XML), optionally signing it with the system `shortcuts sign`.

import Foundation

enum IOSSyncShortcutBuilder {
    private enum U {
        nonisolated static let host = "E101E101-E101-E101-E101-E101E101E101"
        nonisolated static let pairing = "E202E202-E202-E202-E202-E202E202E202"
        nonisolated static let portsList = "E303E303-E303-E303-E303-E303E303E303"
        nonisolated static let menu = "E404E404-E404-E404-E404-E404E404E404"
        nonisolated static let groupPull = "E500E500-E500-E500-E500-E500E500E500"
        nonisolated static let repeatPullStart = "E501E501-E501-E501-E501-E501E501E501"
        nonisolated static let repeatPullEnd = "E606E606-E606-E606-E606-E606E606E606"
        nonisolated static let urlTextPull = "E707E707-E707-E707-E707-E707E707E707"
        nonisolated static let downloadPull = "E808E808-E808-E808-E808-E808E808E808"
        nonisolated static let getClipboard = "EC0CEC0C-EC0C-EC0C-EC0C-EC0CEC0CEC0C"
        nonisolated static let groupPush = "E600E600-E600-E600-E600-E600E600E600"
        nonisolated static let repeatPushStart = "E611E611-E611-E611-E611-E611E611E611"
        nonisolated static let repeatPushEnd = "EE0EEE0E-EE0E-EE0E-EE0E-EE0EEE0EEE0E"
        nonisolated static let urlTextPush = "EF0FEF0F-EF0F-EF0F-EF0F-EF0FEF0FEF0F"
        nonisolated static let downloadPush = "F010F010-F010-F010-F010-F010F010F010"
        /// Pull: `error` / `text` from the server JSON (dictionary key lookup) and the matching "If" groups.
        nonisolated static let pullDictError = "F110F110-F110-F110-F110-F110F110F110"
        nonisolated static let pullDictMessage = "F111F111-F111-F111-F111-F111F111F111"
        nonisolated static let pullDictText = "F112F112-F112-F112-F112-F112F112F112"
        nonisolated static let groupPullIfError = "F113F113-F113-F113-F113-F113F113F113"
        nonisolated static let groupPullIfText = "F114F114-F114-F114-F114-F114F114F114"
        /// Push: JSON `error` / `message`.
        nonisolated static let pushDictError = "F115F115-F115-F115-F115-F115F115F115"
        nonisolated static let pushDictMessage = "F116F116-F116-F116-F116-F116F116F116"
        nonisolated static let groupPushIfError = "F117F117-F117-F117-F117-F117F117F117"
        /// Unified download: `downloadToken`, binary GET, multi-file check on the upload side, etc.
        nonisolated static let pullDictDownloadToken = "F118F118-F118-F118-F118-F118F118F118"
        nonisolated static let urlTextPullBinaryDL = "F119F119-F119-F119-F119-F119F119F119"
        nonisolated static let downloadBinaryGet = "F11AF11A-F11A-F11A-F11A-F11AF11AF11A"
        nonisolated static let groupPullIfToken = "F11BF11B-F11B-F11B-F11B-F11BF11BF11B"
        /// Number of generic "File" items on the clipboard: detects "multiple files/attachments"; >= 2 prompts unsupported.
        nonisolated static let clipboardFileCount = "F11CF11C-F11C-F11C-F11C-F11CF11CF11C"
        /// Number of items coerced to the system "File" type: plain text counts as 1 on some iOS versions, so combine with the string item count when branching.
        nonisolated static let clipboardStrictFileCount = "F128F128-F128-F128-F128-F128F128F128"
        /// Number of items coerced to "Image": screenshots / single-image clipboards go via binary.
        nonisolated static let clipboardImageItemCount = "F129F129-F129-F129-F129-F129F129F129"
        /// Number of items coerced to "String": with a string and no image, prefer JSON text/push so plain text does not go via binary.
        nonisolated static let clipboardStringItemCount = "F133F133-F133-F133-F133-F133F133F133"
        nonisolated static let groupPushMultiFile = "F11DF11D-F11D-F11D-F11D-F11DF11DF11D"
        /// Upload branch: image present -> binary; otherwise, if a "strict file" exists, then check for a string.
        nonisolated static let groupPushIfImage = "F130F130-F130-F130-F130-F130F130F130"
        nonisolated static let groupPushIfStrictFile = "F131F131-F131-F131-F131-F131F131F131"
        nonisolated static let groupPushIfStrictHasString = "F132F132-F132-F132-F132-F132F132F132"
        nonisolated static let urlTextPushBinary = "F11FF11F-F11F-F11F-F11F-F11FF11FF11F"
        nonisolated static let downloadPushBinary = "F120F120-F120-F120-F120-F120F120F120"
        nonisolated static let pushBinDictError = "F121F121-F121-F121-F121-F121F121F121"
        nonisolated static let pushBinDictMessage = "F122F122-F122-F122-F122-F122F122F122"
        nonisolated static let groupPushBinIfError = "F123F123-F123-F123-F123-F123F123F123"
    }

    private enum BuildError: Error {
        case pairingActionNotFound
    }

    private enum L {
        nonisolated static var importQuestionLabel: String {
            NSLocalizedString("Deck 配对码", comment: "iOS sync shortcut import question label")
        }

        nonisolated static var introNote: String {
            NSLocalizedString("Deck ↔ iPhone：安装快捷指令时会提示输入配对码一次；之后长期有效。", comment: "iOS sync shortcut intro note")
        }

        nonisolated static var networkNote: String {
            NSLocalizedString("由 Mac 端 Deck 预填局域网地址；若换 Wi‑Fi 请在 Mac 设置页重新生成二维码安装。", comment: "iOS sync shortcut network note")
        }

        nonisolated static var menuPrompt: String {
            NSLocalizedString("Deck iOS 同步", comment: "iOS Sync shortcut title")
        }

        nonisolated static var menuItemDownloadClipboard: String {
            NSLocalizedString("下载剪贴板", comment: "iOS sync shortcut menu item: download clipboard")
        }

        nonisolated static var menuItemUploadClipboard: String {
            NSLocalizedString("上传剪贴板", comment: "iOS sync shortcut menu item: upload clipboard")
        }
    }

    private nonisolated static func reportBuildError(_ message: String) {
        Task { @MainActor in
            log.error(message)
        }
    }

    nonisolated static func makeShortcutData(workflowName: String, host: String, ports: [Int]) throws -> Data {
        let portStrings = ports.map { String($0) }
        let actions = buildActions(host: host, portStrings: portStrings)
        guard let pairingActionIndex = actions.firstIndex(where: { action in
            guard let id = action["WFWorkflowActionIdentifier"] as? String,
                  id == "is.workflow.actions.gettext",
                  let params = action["WFWorkflowActionParameters"] as? [String: Any],
                  let uuid = params["UUID"] as? String else { return false }
            return uuid == U.pairing
        }) else {
            throw BuildError.pairingActionNotFound
        }
        let importQuestions: [[String: Any]] = [
            [
                "ActionIndex": pairingActionIndex,
                "Category": "Parameter",
                "DefaultValue": "",
                "ParameterKey": "WFTextActionText",
                "Text": L.importQuestionLabel
            ] as [String: Any]
        ]
        let root: [String: Any] = [
            "WFWorkflowActions": actions,
            "WFWorkflowClientVersion": "2700.0.4",
            "WFWorkflowHasOutputFallback": false,
            "WFWorkflowIcon": [
                "WFWorkflowIconGlyphNumber": 59774,
                "WFWorkflowIconStartColor": 4282601983
            ] as [String: Any],
            "WFWorkflowImportQuestions": importQuestions,
            "WFWorkflowMinimumClientVersion": 900,
            "WFWorkflowMinimumClientVersionString": "900",
            "WFWorkflowName": workflowName,
            "WFWorkflowOutputContentItemClasses": [] as [Any],
            "WFWorkflowTypes": [] as [Any]
        ]
        return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }

    /// A workflow built locally is an XML plist; iPhone only accepts packages signed by the system `shortcuts sign`.
    /// - Returns: the file data to serve; if `signingWarning` is non-empty, signing failed or errored and iOS will usually reject the import.
    nonisolated static func signForIOSImport(_ data: Data) -> (data: Data, signingWarning: String?) {
        if !dataAppearsUnsignedXMLShortcut(data) {
            return (data, nil)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deck-ios-sync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let u = dir.appendingPathComponent("unsigned.shortcut")
            let s = dir.appendingPathComponent("signed.shortcut")
            try data.write(to: u)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["sign", "--mode", "anyone", "--input", u.path, "--output", s.path]
            let errPipe = Pipe()
            p.standardError = errPipe
            try p.run()
            p.waitUntilExit()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if p.terminationStatus == 0 {
                let signed = try Data(contentsOf: s)
                if dataAppearsUnsignedXMLShortcut(signed) {
                    reportBuildError("IOSSync: shortcuts sign returned non-package output")
                    let msg = NSLocalizedString("签名结果仍像未封装文件，iPhone 可能无法安装。", comment: "iOS sync shortcut sign odd")
                    return (signed, msg)
                }
                return (signed, nil)
            }
            reportBuildError("IOSSync: shortcuts sign failed status=\(p.terminationStatus) stderr=\(errStr)")
            let detail = errStr.isEmpty ? "exit \(p.terminationStatus)" : errStr
            let msg = String.localizedStringWithFormat(
                NSLocalizedString("未能完成签名（%@）。iPhone 无法导入未签名快捷指令：请用 Mac「终端」对 .shortcut 执行 shortcuts sign，或使用设置页的「保存已签名快捷指令」。", comment: "iOS sync shortcut sign failed"),
                detail
            )
            return (data, msg)
        } catch {
            reportBuildError("IOSSync: shortcuts sign error: \(error.localizedDescription)")
            let msg = String.localizedStringWithFormat(
                NSLocalizedString("无法调用 shortcuts（%@）。请确认本机为 macOS 且已安装「快捷指令」。", comment: "iOS sync shortcut sign spawn failed"),
                error.localizedDescription
            )
            return (data, msg)
        }
    }

    /// An unsigned workflow generated by Deck (XML plist) usually starts with `<?xml` / `<plist`; signed packages are mostly binary containers and no longer look like XML.
    nonisolated static func dataAppearsUnsignedXMLShortcut(_ data: Data) -> Bool {
        let n = min(256, data.count)
        guard n >= 2 else { return false }
        let prefix = data.prefix(n)
        guard let s = String(data: prefix, encoding: .utf8) else { return false }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("<?xml") || t.hasPrefix("<plist")
    }

    private nonisolated static func buildActions(host: String, portStrings: [String]) -> [[String: Any]] {
        var a: [[String: Any]] = []
        let downloadItem = L.menuItemDownloadClipboard
        let uploadItem = L.menuItemUploadClipboard

        a.append(comment(L.introNote))
        a.append(comment(L.networkNote))
        a.append(textAction(uuid: U.host, text: host))
        a.append(textAction(uuid: U.pairing, text: ""))
        a.append(listAction(uuid: U.portsList, items: portStrings))

        a.append(menuStart(group: U.menu, prompt: L.menuPrompt, items: [downloadItem, uploadItem]))
        a.append(menuCase(group: U.menu, title: downloadItem))
        a.append(contentsOf: pullPortLoop())
        a.append(menuCase(group: U.menu, title: uploadItem))
        a.append(contentsOf: pushPortLoop())
        a.append(menuEnd(group: U.menu))

        return a
    }

    private nonisolated static func pullPortLoop() -> [[String: Any]] {
        var b: [[String: Any]] = []
        b.append(repeatEachStart(grouping: U.groupPull, startUUID: U.repeatPullStart, listUUID: U.portsList))
        b.append(getTextURLItemPull(hostUUID: U.host))
        b.append(downloadPull(textSourceUUID: U.urlTextPull, pairingUUID: U.pairing))
        // JSON: `error` -> show `message`; `text` -> write to clipboard; `downloadToken` -> GET binary, then write to clipboard.
        b.append(getDictionaryValue(uuid: U.pullDictError, fromDownloadUUID: U.downloadPull, key: "error"))
        b.append(conditionalIfHasAnyValue(group: U.groupPullIfError, actionUUID: U.pullDictError, outputName: "Dictionary Value"))
        b.append(getDictionaryValue(uuid: U.pullDictMessage, fromDownloadUUID: U.downloadPull, key: "message"))
        b.append(notification(title: "Deck", bodyVariableActionUUID: U.pullDictMessage))
        b.append(shortcutExit)
        b.append(conditionalOtherwise(group: U.groupPullIfError))
        b.append(getDictionaryValue(uuid: U.pullDictText, fromDownloadUUID: U.downloadPull, key: "text"))
        b.append(conditionalIfHasAnyValue(group: U.groupPullIfText, actionUUID: U.pullDictText, outputName: "Dictionary Value"))
        b.append(setClipboard(fromActionUUID: U.pullDictText, outputName: "Dictionary Value"))
        b.append(notification(title: "Deck", body: NSLocalizedString("已从 Deck 获取内容并写入剪贴板", comment: "iOS sync shortcut pull success any")))
        b.append(shortcutExit)
        b.append(conditionalOtherwise(group: U.groupPullIfText))
        b.append(getDictionaryValue(uuid: U.pullDictDownloadToken, fromDownloadUUID: U.downloadPull, key: "downloadToken"))
        b.append(conditionalIfHasAnyValue(group: U.groupPullIfToken, actionUUID: U.pullDictDownloadToken, outputName: "Dictionary Value"))
        b.append(getTextURLPullBinaryDownload(hostUUID: U.host, tokenDictUUID: U.pullDictDownloadToken))
        b.append(downloadBinaryGET(textSourceUUID: U.urlTextPullBinaryDL))
        b.append(setClipboard(fromActionUUID: U.downloadBinaryGet, outputName: "Contents of URL"))
        b.append(notification(title: "Deck", body: NSLocalizedString("已从 Deck 获取内容并写入剪贴板", comment: "iOS sync shortcut pull success any")))
        b.append(shortcutExit)
        b.append(conditionalOtherwise(group: U.groupPullIfToken))
        b.append(notification(title: "Deck", body: NSLocalizedString("Deck 暂无可同步内容", comment: "iOS sync shortcut pull empty unified")))
        b.append(shortcutExit)
        b.append(conditionalEnd(group: U.groupPullIfToken))
        b.append(conditionalEnd(group: U.groupPullIfText))
        b.append(conditionalEnd(group: U.groupPullIfError))
        b.append(repeatEachEnd(grouping: U.groupPull, endUUID: U.repeatPullEnd))
        b.append(notification(title: "Deck", body: NSLocalizedString("未找到 Deck（请确认已开启服务、处于同一网络，或重新扫码安装快捷指令）", comment: "iOS sync shortcut network_failed")))
        return b
    }

    private nonisolated static func pushPortLoop() -> [[String: Any]] {
        var b: [[String: Any]] = []
        b.append(getClipboardAction(uuid: U.getClipboard))
        b.append(repeatEachStart(grouping: U.groupPush, startUUID: U.repeatPushStart, listUUID: U.portsList))
        // Uploads always go through binary/push: the server promotes obvious plain-text requests to text items.
        // This keeps the "Upload / Download" menu items while dropping repeated clipboard type coercion/counting on iOS;
        // files and images are also no longer parsed twice before the real upload, reducing Shortcuts stalls and frame-stream style interruptions.
        b.append(contentsOf: pushBinaryUploadSequence())
        b.append(repeatEachEnd(grouping: U.groupPush, endUUID: U.repeatPushEnd))
        b.append(notification(title: "Deck", body: NSLocalizedString("上传失败（未连接 Mac 或所有端口均无响应，请检查网络后重试）", comment: "iOS sync shortcut push network_failed")))
        return b
    }

    /// Action sequence for `POST /ios-sync/v1/binary/push` (clipboard coerced to a file).
    private nonisolated static func pushBinaryUploadSequence() -> [[String: Any]] {
        var b: [[String: Any]] = []
        b.append(getTextURLBinaryPush(hostUUID: U.host))
        b.append(downloadPushBinary(textSourceUUID: U.urlTextPushBinary, pairingUUID: U.pairing, clipboardUUID: U.getClipboard))
        b.append(getDictionaryValue(uuid: U.pushBinDictError, fromDownloadUUID: U.downloadPushBinary, key: "error"))
        b.append(conditionalIfHasAnyValue(group: U.groupPushBinIfError, actionUUID: U.pushBinDictError, outputName: "Dictionary Value"))
        b.append(getDictionaryValue(uuid: U.pushBinDictMessage, fromDownloadUUID: U.downloadPushBinary, key: "message"))
        b.append(notification(title: "Deck", bodyVariableActionUUID: U.pushBinDictMessage))
        b.append(shortcutExit)
        b.append(conditionalOtherwise(group: U.groupPushBinIfError))
        b.append(notification(title: "Deck", body: NSLocalizedString("已同步到 Deck", comment: "iOS sync shortcut push success")))
        b.append(shortcutExit)
        b.append(conditionalEnd(group: U.groupPushBinIfError))
        return b
    }

    /// Action sequence for the `POST /ios-sync/v1/text/push` JSON.
    private nonisolated static func pushTextJSONSequence() -> [[String: Any]] {
        var b: [[String: Any]] = []
        b.append(getTextURLPush(hostUUID: U.host))
        b.append(downloadPush(textSourceUUID: U.urlTextPush, pairingUUID: U.pairing, clipboardUUID: U.getClipboard))
        b.append(getDictionaryValue(uuid: U.pushDictError, fromDownloadUUID: U.downloadPush, key: "error"))
        b.append(conditionalIfHasAnyValue(group: U.groupPushIfError, actionUUID: U.pushDictError, outputName: "Dictionary Value"))
        b.append(getDictionaryValue(uuid: U.pushDictMessage, fromDownloadUUID: U.downloadPush, key: "message"))
        b.append(notification(title: "Deck", bodyVariableActionUUID: U.pushDictMessage))
        b.append(shortcutExit)
        b.append(conditionalOtherwise(group: U.groupPushIfError))
        b.append(notification(title: "Deck", body: NSLocalizedString("已同步到 Deck", comment: "iOS sync shortcut push success")))
        b.append(shortcutExit)
        b.append(conditionalEnd(group: U.groupPushIfError))
        return b
    }

    // MARK: - Action factories

    private nonisolated static func comment(_ text: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.comment",
            "WFWorkflowActionParameters": [
                "WFCommentActionText": text
            ] as [String: Any]
        ]
    }

    private nonisolated static func textAction(uuid: String, text: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.gettext",
            "WFWorkflowActionParameters": [
                "UUID": uuid,
                "WFTextActionText": text
            ] as [String: Any]
        ]
    }

    private nonisolated static func listAction(uuid: String, items: [String]) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.list",
            "WFWorkflowActionParameters": [
                "UUID": uuid,
                "WFItems": items
            ] as [String: Any]
        ]
    }

    private nonisolated static func menuStart(group: String, prompt: String, items: [String]) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.choosefrommenu",
            "WFWorkflowActionParameters": [
                "GroupingIdentifier": group,
                "WFControlFlowMode": 0,
                "WFMenuPrompt": prompt,
                "WFMenuItems": items
            ] as [String: Any]
        ]
    }

    private nonisolated static func menuCase(group: String, title: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.choosefrommenu",
            "WFWorkflowActionParameters": [
                "GroupingIdentifier": group,
                "WFControlFlowMode": 1,
                "WFMenuItemTitle": title
            ] as [String: Any]
        ]
    }

    private nonisolated static func menuEnd(group: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.choosefrommenu",
            "WFWorkflowActionParameters": [
                "GroupingIdentifier": group,
                "WFControlFlowMode": 2
            ] as [String: Any]
        ]
    }

    private nonisolated static func repeatEachStart(grouping: String, startUUID: String, listUUID: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.repeat.each",
            "WFWorkflowActionParameters": [
                "UUID": startUUID,
                "GroupingIdentifier": grouping,
                "WFControlFlowMode": 0,
                "WFInput": variableAttachment(uuid: listUUID, outputName: "List")
            ] as [String: Any]
        ]
    }

    private nonisolated static func repeatEachEnd(grouping: String, endUUID: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.repeat.each",
            "WFWorkflowActionParameters": [
                "UUID": endUUID,
                "GroupingIdentifier": grouping,
                "WFControlFlowMode": 2
            ] as [String: Any]
        ]
    }

    /// `WFCondition` 100: input has any value (JSON key exists, or a legacy plain response has a body).
    private nonisolated static func conditionalIfHasAnyValue(group: String, actionUUID: String, outputName: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.conditional",
            "WFWorkflowActionParameters": [
                "GroupingIdentifier": group,
                "WFControlFlowMode": 0,
                "WFCondition": 100,
                "WFInput": conditionalVariableWrappingActionOutput(uuid: actionUUID, outputName: outputName)
            ] as [String: Any]
        ]
    }

    private nonisolated static func conditionalOtherwise(group: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.conditional",
            "WFWorkflowActionParameters": [
                "GroupingIdentifier": group,
                "WFControlFlowMode": 1
            ] as [String: Any]
        ]
    }

    private nonisolated static func conditionalEnd(group: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.conditional",
            "WFWorkflowActionParameters": [
                "GroupingIdentifier": group,
                "WFControlFlowMode": 2
            ] as [String: Any]
        ]
    }

    /// Same reference format as the "If" action's reference to the previous action output in an unsigned shortcut (`WFInput` -> Variable -> ActionOutput).
    private nonisolated static func conditionalVariableWrappingActionOutput(uuid: String, outputName: String) -> [String: Any] {
        [
            "Type": "Variable",
            "Variable": [
                "Value": [
                    "OutputUUID": uuid,
                    "OutputName": outputName,
                    "Type": "ActionOutput"
                ] as [String: Any],
                "WFSerializationType": "WFTextTokenAttachment"
            ] as [String: Any]
        ] as [String: Any]
    }

    private nonisolated static func getTextURLItemPull(hostUUID: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.gettext",
            "WFWorkflowActionParameters": [
                "UUID": U.urlTextPull,
                "WFTextActionText": urlHostPortToken(hostUUID: hostUUID, repeatUUID: U.repeatPullStart, pathSuffix: "/ios-sync/v1/item/pull")
            ] as [String: Any]
        ]
    }

    private nonisolated static func getTextURLPullBinaryDownload(hostUUID: String, tokenDictUUID: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.gettext",
            "WFWorkflowActionParameters": [
                "UUID": U.urlTextPullBinaryDL,
                "WFTextActionText": urlHostPortTokenDownload(hostUUID: hostUUID, repeatUUID: U.repeatPullStart, tokenDictUUID: tokenDictUUID)
            ] as [String: Any]
        ]
    }

    private nonisolated static func getTextURLPush(hostUUID: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.gettext",
            "WFWorkflowActionParameters": [
                "UUID": U.urlTextPush,
                "WFTextActionText": urlHostPortToken(hostUUID: hostUUID, repeatUUID: U.repeatPushStart, pathSuffix: "/ios-sync/v1/text/push")
            ] as [String: Any]
        ]
    }

    private nonisolated static func getTextURLBinaryPush(hostUUID: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.gettext",
            "WFWorkflowActionParameters": [
                "UUID": U.urlTextPushBinary,
                "WFTextActionText": urlHostPortToken(hostUUID: hostUUID, repeatUUID: U.repeatPushStart, pathSuffix: "/ios-sync/v1/binary/push")
            ] as [String: Any]
        ]
    }

    private nonisolated static func downloadBinaryGET(textSourceUUID: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.downloadurl",
            "WFWorkflowActionParameters": [
                "UUID": U.downloadBinaryGet,
                "Advanced": true,
                "WFURL": variableStringToken(uuid: textSourceUUID, outputName: "Text"),
                "WFHTTPMethod": "GET",
                "WFHTTPHeaders": dictionaryField([("Accept", "*/*")])
            ] as [String: Any]
        ]
    }

    private nonisolated static func downloadPushBinary(textSourceUUID: String, pairingUUID: String, clipboardUUID: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.downloadurl",
            "WFWorkflowActionParameters": [
                "UUID": U.downloadPushBinary,
                "Advanced": true,
                "ShowHeaders": true,
                "WFURL": variableStringToken(uuid: textSourceUUID, outputName: "Text"),
                "WFHTTPMethod": "POST",
                "WFHTTPBodyType": "File",
                "WFHTTPHeaders": binaryPushHTTPHeaders(pairingUUID: pairingUUID),
                "WFRequestVariable": clipboardAsFileVariable(clipboardUUID: clipboardUUID)
            ] as [String: Any]
        ]
    }

    private nonisolated static func binaryPushHTTPHeaders(pairingUUID: String) -> [String: Any] {
        let items: [[String: Any]] = [
            [
                "WFItemType": 0,
                "WFKey": plainToken("Accept"),
                "WFValue": plainToken("application/json")
            ],
            [
                "WFItemType": 0,
                "WFKey": plainToken("X-Deck-Pairing-Code"),
                "WFValue": variableStringToken(uuid: pairingUUID, outputName: "Text")
            ]
        ]
        return [
            "Value": [
                "WFDictionaryFieldValueItems": items
            ] as [String: Any],
            "WFSerializationType": "WFDictionaryFieldValue"
        ]
    }

    private nonisolated static func clipboardAsFileVariable(clipboardUUID: String) -> [String: Any] {
        [
            "Value": [
                "OutputUUID": clipboardUUID,
                "OutputName": "Clipboard",
                "Type": "ActionOutput",
                "Aggrandizements": [
                    [
                        "CoercionItemClass": "WFGenericFileContentItem",
                        "Type": "WFCoercionVariableAggrandizement"
                    ]
                ]
            ] as [String: Any],
            "WFSerializationType": "WFTextTokenAttachment"
        ]
    }

    /// Item count after generic file coercion; greater than 1 when the clipboard has multiple parts that count as attachments, used to prompt "multiple files".
    private nonisolated static func countClipboardFileItems(uuid: String, clipboardUUID: String) -> [String: Any] {
        countClipboardItems(uuid: uuid, clipboardUUID: clipboardUUID, coercionItemClass: "WFGenericFileContentItem")
    }

    private nonisolated static func countClipboardItems(uuid: String, clipboardUUID: String, coercionItemClass: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.count",
            "WFWorkflowActionParameters": [
                "UUID": uuid,
                "CustomOutputName": "Count",
                "WFCountType": "Items",
                "Input": [
                    "Value": [
                        "OutputUUID": clipboardUUID,
                        "OutputName": "Clipboard",
                        "Type": "ActionOutput",
                        "Aggrandizements": [
                            [
                                "CoercionItemClass": coercionItemClass,
                                "Type": "WFCoercionVariableAggrandizement"
                            ]
                        ]
                    ] as [String: Any],
                    "WFSerializationType": "WFTextTokenAttachment"
                ] as [String: Any]
            ] as [String: Any]
        ]
    }

    private nonisolated static func conditionalIfCountGreaterThan(group: String, countUUID: String, threshold: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.conditional",
            "WFWorkflowActionParameters": [
                "GroupingIdentifier": group,
                "WFControlFlowMode": 0,
                "WFCondition": 2,
                "WFNumberValue": threshold,
                "WFInput": [
                    "Type": "Variable",
                    "Variable": [
                        "Value": [
                            "OutputUUID": countUUID,
                            "OutputName": "Count",
                            "Type": "ActionOutput"
                        ] as [String: Any],
                        "WFSerializationType": "WFTextTokenAttachment"
                    ] as [String: Any]
                ] as [String: Any]
            ] as [String: Any]
        ]
    }

    private nonisolated static func downloadPull(textSourceUUID: String, pairingUUID: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.downloadurl",
            "WFWorkflowActionParameters": [
                "UUID": U.downloadPull,
                // Serialized the same as pairingCode in the body: `WFTextTokenString` + U+FFFC + attachmentsByRange.
                // On iOS 26+, `WFURL` with only a `WFTextTokenAttachment` often degrades in the UI to an unbound "URL" placeholder.
                "WFURL": variableStringToken(uuid: textSourceUUID, outputName: "Text"),
                "WFHTTPMethod": "POST",
                "WFHTTPBodyType": "JSON",
                "WFHTTPHeaders": dictionaryField([
                    ("Accept", "application/json"),
                    ("Content-Type", "application/json")
                ]),
                "WFJSONValues": jsonPairingOnly(pairingUUID: pairingUUID)
            ] as [String: Any]
        ]
    }

    private nonisolated static func downloadPush(textSourceUUID: String, pairingUUID: String, clipboardUUID: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.downloadurl",
            "WFWorkflowActionParameters": [
                "UUID": U.downloadPush,
                "WFURL": variableStringToken(uuid: textSourceUUID, outputName: "Text"),
                "WFHTTPMethod": "POST",
                "WFHTTPBodyType": "JSON",
                "WFHTTPHeaders": dictionaryField([
                    ("Accept", "application/json"),
                    ("Content-Type", "application/json")
                ]),
                "WFJSONValues": jsonPairingAndText(pairingUUID: pairingUUID, clipboardUUID: clipboardUUID)
            ] as [String: Any]
        ]
    }

    private nonisolated static func setClipboard(fromActionUUID: String, outputName: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.setclipboard",
            "WFWorkflowActionParameters": [
                "WFInput": variableAttachment(uuid: fromActionUUID, outputName: outputName)
            ] as [String: Any]
        ]
    }

    private nonisolated static func getDictionaryValue(uuid: String, fromDownloadUUID: String, key: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.getvalueforkey",
            "WFWorkflowActionParameters": [
                "UUID": uuid,
                "WFInput": variableAttachment(uuid: fromDownloadUUID, outputName: "Contents of URL"),
                "WFGetDictionaryValueType": "Value",
                "WFDictionaryKey": key
            ] as [String: Any]
        ]
    }

    private nonisolated static func getClipboardAction(uuid: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.getclipboard",
            "WFWorkflowActionParameters": [
                "UUID": uuid
            ] as [String: Any]
        ]
    }

    private nonisolated static func notification(title: String, body: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.notification",
            "WFWorkflowActionParameters": [
                "WFNotificationActionTitle": title,
                "WFNotificationActionBody": body
            ] as [String: Any]
        ]
    }

    /// Notification body is the previous action's "dictionary value" output (the server's `message`).
    private nonisolated static func notification(title: String, bodyVariableActionUUID: String) -> [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.notification",
            "WFWorkflowActionParameters": [
                "WFNotificationActionTitle": title,
                "WFNotificationActionBody": variableStringToken(uuid: bodyVariableActionUUID, outputName: "Dictionary Value")
            ] as [String: Any]
        ]
    }

    private nonisolated static var shortcutExit: [String: Any] {
        [
            "WFWorkflowActionIdentifier": "is.workflow.actions.exit",
            "WFWorkflowActionParameters": [:] as [String: Any]
        ]
    }

    // MARK: - Serialization helpers

    /// References the previous action's magic variable (`OutputUUID` + `OutputName`, same as the variable chosen in Shortcuts).
    private nonisolated static func variableAttachment(uuid: String, outputName: String) -> [String: Any] {
        [
            "Value": [
                "OutputUUID": uuid,
                "OutputName": outputName,
                "Type": "ActionOutput"
            ] as [String: Any],
            "WFSerializationType": "WFTextTokenAttachment"
        ]
    }

    /// Inserts a variable at a UTF-16 range (same as Shortcuts `attachmentsByRange`).
    private nonisolated static func urlHostPortToken(hostUUID: String, repeatUUID: String, pathSuffix: String) -> [String: Any] {
        let raw = "http://\u{FFFC}:\u{FFFC}\(pathSuffix)" as NSString
        let sep = "\u{FFFC}" as NSString
        var ranges: [NSRange] = []
        var search = NSRange(location: 0, length: raw.length)
        while search.length > 0 {
            let r = raw.range(of: sep as String, options: [], range: search)
            if r.location == NSNotFound { break }
            ranges.append(r)
            let next = r.location + r.length
            search = NSRange(location: next, length: raw.length - next)
        }
        guard ranges.count >= 2 else {
            let fallback = "http://\u{FFFC}:\u{FFFC}\(pathSuffix)"
            return textTokenString(fallback, attachments: [
                ("{7, 1}", hostUUID, "Text"),
                ("{9, 1}", repeatUUID, "Repeat Item")
            ])
        }
        let k0 = "{\(ranges[0].location), \(ranges[0].length)}"
        let k1 = "{\(ranges[1].location), \(ranges[1].length)}"
        return textTokenString(raw as String, attachments: [
            (k0, hostUUID, "Text"),
            (k1, repeatUUID, "Repeat Item")
        ])
    }

    /// `http://host:port/ios-sync/v1/item/download/token`
    private nonisolated static func urlHostPortTokenDownload(hostUUID: String, repeatUUID: String, tokenDictUUID: String) -> [String: Any] {
        let raw = "http://\u{FFFC}:\u{FFFC}/ios-sync/v1/item/download/\u{FFFC}" as NSString
        let sep = "\u{FFFC}" as NSString
        var ranges: [NSRange] = []
        var search = NSRange(location: 0, length: raw.length)
        while search.length > 0 {
            let r = raw.range(of: sep as String, options: [], range: search)
            if r.location == NSNotFound { break }
            ranges.append(r)
            let next = r.location + r.length
            search = NSRange(location: next, length: raw.length - next)
        }
        guard ranges.count >= 3 else {
            let fallback = "http://\u{FFFC}:\u{FFFC}/ios-sync/v1/item/download/\u{FFFC}"
            return textTokenString(fallback, attachments: [
                ("{7, 1}", hostUUID, "Text"),
                ("{9, 1}", repeatUUID, "Repeat Item"),
                ("{40, 1}", tokenDictUUID, "Dictionary Value")
            ])
        }
        let k0 = "{\(ranges[0].location), \(ranges[0].length)}"
        let k1 = "{\(ranges[1].location), \(ranges[1].length)}"
        let k2 = "{\(ranges[2].location), \(ranges[2].length)}"
        return textTokenString(raw as String, attachments: [
            (k0, hostUUID, "Text"),
            (k1, repeatUUID, "Repeat Item"),
            (k2, tokenDictUUID, "Dictionary Value")
        ])
    }

    private nonisolated static func textTokenString(_ pattern: String, attachments: [(String, String, String)]) -> [String: Any] {
        var dict: [String: Any] = [:]
        for (range, uuid, name) in attachments {
            dict[range] = [
                "OutputUUID": uuid,
                "OutputName": name,
                "Type": "ActionOutput"
            ] as [String: Any]
        }
        return [
            "Value": [
                "attachmentsByRange": dict,
                "string": pattern
            ] as [String: Any],
            "WFSerializationType": "WFTextTokenString"
        ]
    }

    private nonisolated static func dictionaryField(_ pairs: [(String, String)]) -> [String: Any] {
        let items: [[String: Any]] = pairs.map { key, val in
            [
                "WFItemType": 0,
                "WFKey": plainToken(key),
                "WFValue": plainToken(val)
            ] as [String: Any]
        }
        return [
            "Value": [
                "WFDictionaryFieldValueItems": items
            ] as [String: Any],
            "WFSerializationType": "WFDictionaryFieldValue"
        ]
    }

    private nonisolated static func plainToken(_ s: String) -> [String: Any] {
        [
            "Value": [
                "string": s
            ] as [String: Any],
            "WFSerializationType": "WFTextTokenString"
        ]
    }

    private nonisolated static func jsonPairingOnly(pairingUUID: String) -> [String: Any] {
        let items: [[String: Any]] = [
            [
                "WFItemType": 0,
                "WFKey": plainToken("pairingCode"),
                "WFValue": variableStringToken(uuid: pairingUUID, outputName: "Text")
            ]
        ]
        return [
            "Value": [
                "WFDictionaryFieldValueItems": items
            ] as [String: Any],
            "WFSerializationType": "WFDictionaryFieldValue"
        ]
    }

    private nonisolated static func jsonPairingAndText(pairingUUID: String, clipboardUUID: String) -> [String: Any] {
        let items: [[String: Any]] = [
            [
                "WFItemType": 0,
                "WFKey": plainToken("pairingCode"),
                "WFValue": variableStringToken(uuid: pairingUUID, outputName: "Text")
            ],
            [
                "WFItemType": 0,
                "WFKey": plainToken("text"),
                "WFValue": variableStringToken(uuid: clipboardUUID, outputName: "Clipboard")
            ]
        ]
        return [
            "Value": [
                "WFDictionaryFieldValueItems": items
            ] as [String: Any],
            "WFSerializationType": "WFDictionaryFieldValue"
        ]
    }

    private nonisolated static func variableStringToken(uuid: String, outputName: String) -> [String: Any] {
        [
            "Value": [
                "attachmentsByRange": [
                    "{0, 1}": [
                        "OutputUUID": uuid,
                        "OutputName": outputName,
                        "Type": "ActionOutput"
                    ] as [String: Any]
                ] as [String: Any],
                "string": "\u{FFFC}"
            ] as [String: Any],
            "WFSerializationType": "WFTextTokenString"
        ]
    }
}

/// Runs plist building and `shortcuts sign` serially on a dedicated actor, so the main thread is not blocked.
actor IOSSyncShortcutSigningWorker {
    static let shared = IOSSyncShortcutSigningWorker()

    private init() {}

    func buildAndSign(host: String, ports: [Int], workflowName: String) throws -> (data: Data, signingWarning: String?) {
        let raw = try IOSSyncShortcutBuilder.makeShortcutData(
            workflowName: workflowName,
            host: host,
            ports: ports
        )
        return IOSSyncShortcutBuilder.signForIOSImport(raw)
    }
}
