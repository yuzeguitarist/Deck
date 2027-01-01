// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import Foundation

extension CloudSyncCheck {
    func sharedTagIdentity() async throws {
        let panel = DeckViewModel.shared
        guard let important = panel.tags.first(where: \.isImportant) else { throw Failure(description: "Important is missing") }
        let personal = panel.addTag(name: important.name, color: important.color)
        let translated = LANSharedTag(name: "Étoilé", colorHex: important.colorHex, role: .important)
        let unspecified = LANSharedTag(name: important.name, colorHex: important.colorHex, role: nil)
        let cases: [(LANSharedTag, DeckTag, String?)] = [
            (important.sharedTag, important, "important"), (personal.sharedTag, personal, "personal"),
            (translated, important, "important"), (unspecified, personal, nil)
        ]
        let direct = LANProtocolV3.directConnectProtocolVersion
        let minimum = LANProtocolV3.directConnectMinimumSupportedVersion
        let peer = LANProtocolV3.multipeerProtocolVersion
        let text = GroupItemPayload(type: "public.utf8-plain-text", itemType: "text", data: Data("x".utf8),
                                    searchText: "x", contentLength: 1, timestamp: now, appName: "Deck")
        for (sent, expected, role) in cases {
            func check<P: Codable>(_ payload: P, tag: (P) -> LANSharedTag?) async throws {
                let data = try JSONEncoder().encode(payload)
                let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                try await expect(fields?["tagRole"] as? String == role, "\(P.self) lost the \(role ?? "unspecified") role")
                let copy = try JSONDecoder().decode(P.self, from: data)
                guard let received = tag(copy) else { throw Failure(description: "\(P.self) lost its tag") }
                let resolved = panel.tagForReceivedItem(received)
                try await expect(received == sent && resolved == expected,
                                 "\(P.self) changed the \(role ?? "unspecified") tag \(sent.name)")
            }
            try await check(DirectTransferPayload(
                type: text.type, itemType: text.itemType, data: text.data, searchText: text.searchText, contentLength: 1,
                timestamp: now, appName: text.appName, protocolVersion: direct, minimumSupportedProtocolVersion: minimum, appVersion: "1"
            ).tagged(sent), tag: { $0.tag })
            try await check(TransferPayload(
                type: text.type, itemType: text.itemType, data: text.data, searchText: text.searchText, contentLength: 1,
                timestamp: now, appName: text.appName, protocolVersion: peer
            ).tagged(sent), tag: { $0.tag })
            for kind in ["data", "archive"] {
                let type = kind == "archive" ? PasteboardType.fileURL.rawValue : text.type
                let itemType = kind == "archive" ? "file" : text.itemType
                let transfer = UUID().uuidString
                try await check(DirectStreamStartPayload(
                    kind: "stream_start", transferId: transfer, role: kind, type: type, itemType: itemType,
                    searchText: text.searchText, contentLength: 1, timestamp: now, appName: text.appName, totalBytes: 1,
                    protocolVersion: direct, minimumSupportedProtocolVersion: minimum, appVersion: "1"
                ).tagged(sent), tag: { $0.tag })
                try await check(MultipeerResourceManifestPayload(
                    transferId: transfer, role: kind, pasteboardType: type, itemType: itemType, searchText: text.searchText,
                    contentLength: 1, timestamp: now, appName: text.appName, isEncrypted: false, protocolVersion: peer
                ).tagged(sent), tag: { $0.tag })
            }
            try await check(GroupTransferPayload(tag: sent, items: [text], protocolVersion: peer), tag: { $0.tag })
        }
    }
}
#endif
