// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import UniformTypeIdentifiers

extension ClipItemCardView {

    func stegoEncodeToImage() async {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let imageData = try? Data(contentsOf: url) else {
            showStegoAlert(
                title: String(localized: "无法读取图片"),
                message: String(localized: "请选择可用的图片文件。")
            )
            return
        }

        guard let stegoData = await SteganographyService.shared.encode(text: item.searchText, into: imageData) else {
            showStegoAlert(
                title: String(localized: "隐写失败"),
                message: String(localized: "图片容量不足或加密失败。")
            )
            return
        }

        let timestamp = Int64(Date().timeIntervalSince1970)
        let newItem = ClipboardItem(
            pasteboardType: .png,
            data: stegoData,
            previewData: nil,
            timestamp: timestamp,
            appPath: Bundle.main.bundlePath,
            appName: "Deck",
            searchText: "",
            contentLength: stegoData.count,
            tagId: -1
        )
        vm.storeAndCopy(newItem)
    }

    func stegoEncodeToText() async {
        guard let encoded = await SteganographyService.shared.encode(text: item.searchText, asZeroWidthWithCover: nil) else {
            showStegoAlert(
                title: String(localized: "隐写失败"),
                message: String(localized: "加密失败或内容为空。")
            )
            return
        }
        let newItem = makeTextItem(from: encoded)
        vm.storeAndCopy(newItem)
    }

    func stegoDecodeFromItem() async {
        guard let decoded = await SteganographyService.shared.decodeIfPossible(from: item) else {
            showStegoAlert(
                title: String(localized: "未检测到隐写内容"),
                message: String(localized: "请确认载体未被压缩或密钥一致。")
            )
            return
        }
        let newItem = makeTextItem(from: decoded)
        vm.storeAndCopy(newItem)
    }

    func makeTextItem(from text: String) -> ClipboardItem {
        let attributed = NSAttributedString(string: text)
        let previewAttr = attributed.length > 250
            ? attributed.attributedSubstring(from: NSMakeRange(0, 250))
            : attributed
        let previewData = previewAttr.toData(with: .string)

        return ClipboardItem(
            pasteboardType: .string,
            data: text.data(using: .utf8) ?? Data(),
            previewData: previewData,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: Bundle.main.bundlePath,
            appName: "Deck",
            searchText: text,
            contentLength: attributed.length,
            tagId: -1
        )
    }

    func showStegoAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "好"))
        alert.runModal()
    }
}
