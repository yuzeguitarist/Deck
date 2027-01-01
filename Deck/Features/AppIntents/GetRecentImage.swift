// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents
import ImageIO
import UniformTypeIdentifiers

struct GetRecentImage: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取最近的图片"
    nonisolated static let description = IntentDescription("获取最近复制的图片")
    
    @MainActor
    func perform() async throws -> some ReturnsValue<IntentFile?> {
        try await AppIntentSecurityGate.requireAccess()
        let items = await DeckDataStore.shared.fetchRecent(count: 1, typeFilter: ["image"])
        guard let data = items.first?.resolvedData(),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image),
              let ext = type.preferredFilenameExtension else {
            return .result(value: nil)
        }

        let file = IntentFile(data: data, filename: "clipboard_image.\(ext)", type: type)
        return .result(value: file)
    }
}
