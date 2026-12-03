// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import AVFoundation
import Carbon
import CoreGraphics

final class LinkCardPasteService {
    static let shared = LinkCardPasteService()

/// Snapshotting a huge clipboard in full can cause OOM,
/// so the total bytes of the snapshot and the bytes of any single type are capped.
    private static let maxSnapshotBytes: Int = 4 * 1024 * 1024
    private static let maxPerTypeBytes: Int = 1 * 1024 * 1024

    private let linkCardURLPasteboardType = NSPasteboard.PasteboardType("com.deck.linkcard.url")
    private let deckPasteboardType = NSPasteboard.PasteboardType("com.deck.source")

    private init() {}

    private struct PasteboardSnapshotItem {
        let dataByType: [(PasteboardType, Data)]
        let stringByType: [(PasteboardType, String)]
    }

    private func urlFromPasteboard(_ pasteboard: NSPasteboard) -> (raw: String, url: URL)? {
        if let text = pasteboard.string(forType: .string),
           let url = text.asCompleteURL() {
            return (text, url)
        }

        if let text = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url")),
           let url = text.asCompleteURL() {
            return (text, url)
        }

        if let text = pasteboard.string(forType: linkCardURLPasteboardType),
           let url = text.asCompleteURL() {
            return (text, url)
        }

        return nil
    }

    private func hasLinkCardImageOnPasteboard(_ pasteboard: NSPasteboard) -> Bool {
        guard let types = pasteboard.types,
              types.contains(linkCardURLPasteboardType) else { return false }
        return types.contains { $0.isImage() }
    }

    private func capturePasteboardSnapshot(_ pasteboard: NSPasteboard) -> [PasteboardSnapshotItem] {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return [] }

        var remainingBudget = Self.maxSnapshotBytes

        return items.map { item in
            var dataByType: [(PasteboardType, Data)] = []
            var stringByType: [(PasteboardType, String)] = []

            for type in item.types {
                // Prefer string first to avoid materializing large binary payloads unnecessarily.
                if let string = item.string(forType: type) {
                    stringByType.append((type, string))
                    continue
                }

                // Avoid capturing large binary/image payloads in memory snapshot.
                if type.isImage() {
                    continue
                }

                guard remainingBudget > 0 else { continue }

                if let data = item.data(forType: type) {
                    guard data.count <= Self.maxPerTypeBytes else { continue }
                    guard data.count <= remainingBudget else { continue }
                    dataByType.append((type, data))
                    remainingBudget -= data.count
                }
            }

            return PasteboardSnapshotItem(dataByType: dataByType, stringByType: stringByType)
        }
    }

    private func restorePasteboard(
        _ pasteboard: NSPasteboard,
        snapshot: [PasteboardSnapshotItem],
        urlString: String
    ) {
        pasteboard.clearContents()

        let restoredItems = snapshot.map { snapshotItem -> NSPasteboardItem in
            let item = NSPasteboardItem()

            for (type, data) in snapshotItem.dataByType {
                item.setData(data, forType: type)
            }

            for (type, string) in snapshotItem.stringByType where item.data(forType: type) == nil {
                item.setString(string, forType: type)
            }

            return item
        }

        if restoredItems.isEmpty {
            let item = NSPasteboardItem()
            item.setString(urlString, forType: .string)
            item.setString(urlString, forType: linkCardURLPasteboardType)
            pasteboard.writeObjects([item])
        } else {
            restoredItems[0].setString(urlString, forType: linkCardURLPasteboardType)
            pasteboard.writeObjects(restoredItems)
        }

        pasteboard.setData(Data([1]), forType: deckPasteboardType)
    }

    func canHandlePasteShortcut() -> Bool {
        guard DeckUserDefaults.enableLinkPreview else { return false }
        guard !PasteQueueService.shared.isQueueMode else { return false }
        guard !ClipboardService.pasteboardHasUniversalClipboardMarker() else { return false }
        return urlFromPasteboard(NSPasteboard.general) != nil
    }

    func handlePasteShortcut() {
        let sourcePasteboard = NSPasteboard.general
        guard !ClipboardService.pasteboardHasUniversalClipboardMarker(sourcePasteboard) else { return }
        guard canHandlePasteShortcut(),
              let (text, url) = urlFromPasteboard(sourcePasteboard) else { return }

        let hasRawURL = sourcePasteboard.string(forType: .string)?.asCompleteURL() != nil
        if !hasRawURL, hasLinkCardImageOnPasteboard(sourcePasteboard) {
            ClipboardService.shared.simulatePaste()
            return
        }

        let sourceChangeCount = sourcePasteboard.changeCount
        let snapshot = capturePasteboardSnapshot(sourcePasteboard)
        let urlPasteboardType = linkCardURLPasteboardType

        Task { [weak self] in
            let metadata = await LinkMetadataService.shared.metadata(for: url, includeImage: true)
            if let image = LinkPreviewImageRenderer.render(metadata: metadata, size: Const.linkCardImageSize),
               let pngData = LinkPreviewImageRenderer.pngData(from: image) {
                let item = ClipboardItem(
                    pasteboardType: .png,
                    data: pngData,
                    previewData: nil,
                    timestamp: Int64(Date().timeIntervalSince1970),
                    appPath: Bundle.main.bundleURL.path,
                    appName: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Deck",
                    searchText: text,
                    contentLength: pngData.count,
                    tagId: -1
                )
                await MainActor.run {
                    let pasteboard = NSPasteboard.general
                    guard pasteboard.changeCount == sourceChangeCount else { return }
                    ClipboardService.shared.paste(item, asPlainText: false)
                    pasteboard.setString(text, forType: urlPasteboardType)
                    let imageChangeCount = pasteboard.changeCount

                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        ClipboardService.shared.simulatePaste()
                    }

                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                        guard let self else { return }
                        guard pasteboard.changeCount == imageChangeCount else { return }
                        self.restorePasteboard(pasteboard, snapshot: snapshot, urlString: text)
                    }
                }
            }
        }
    }
}
