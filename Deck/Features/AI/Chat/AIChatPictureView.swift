// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import ImageIO
import SwiftUI

/// A picture that goes, or went, with a message. It has its size before it is read, so nothing moves
/// when it appears.
struct AIChatPictureView: View {
    let picture: AIPicture
    /// The chat it was saved with.
    let chat: UUID?
    let size: CGSize
    let radius: CGFloat
    @State private var cgImage: CGImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            AIChatColors.block
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(AIChatColors.hairline, lineWidth: 0.5))
        .contentShape(shape)
        .task(id: picture.id) {
            guard cgImage == nil else { return }
            var data = picture.data
            if data == nil, let chat { data = await AIConversationStore.shared.data(of: picture, in: chat) }
            guard let data, !Task.isCancelled else { return }
            let decoded = await Self.thumbnail(of: data, filling: size)
            guard !Task.isCancelled else { return }
            cgImage = decoded
        }
        .onDisappear {
            cgImage = nil
        }
    }

    /// As large as a picture is shown: whole within `limit`, and no larger than it is.
    static func size(of picture: AIPicture, within limit: CGSize) -> CGSize {
        let (width, height) = (CGFloat(picture.width) / 2, CGFloat(picture.height) / 2)
        let scale = min(1, limit.width / width, limit.height / height)
        return CGSize(width: max(40, (width * scale).rounded()), height: max(40, (height * scale).rounded()))
    }

    /// A picture no larger than it is shown: the original may take a hundred times as much memory.
    @concurrent
    private nonisolated static func thumbnail(of data: Data, filling size: CGSize) async -> CGImage? {
        autoreleasepool {
            let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
                  let height = properties[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
            let scale = max(size.width * 2 / width, size.height * 2 / height)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, min(max(width, height), (max(width, height) * scale).rounded(.up)))
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }
}

/// The pictures of a sent message: one as large as fits, several as squares beside each other.
struct AIChatPicturesView: View {
    let pictures: [AIPicture]
    let chat: UUID?

    private static let limit = CGSize(width: 260, height: 200)
    private static let square = CGSize(width: 108, height: 108)
    private static let perLine = 4

    var body: some View {
        if pictures.count == 1, let picture = pictures.first {
            view(of: picture, size: AIChatPictureView.size(of: picture, within: Self.limit))
        } else {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(Array(stride(from: 0, to: pictures.count, by: Self.perLine)), id: \.self) { start in
                    HStack(spacing: 6) {
                        ForEach(pictures[start..<min(start + Self.perLine, pictures.count)]) { view(of: $0, size: Self.square) }
                    }
                }
            }
        }
    }

    private func view(of picture: AIPicture, size: CGSize) -> some View {
        Button { open(picture) } label: {
            AIChatPictureView(picture: picture, chat: chat, size: size, radius: 16)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(NSLocalizedString("图片", comment: "AI chat attachment: a picture without a name"))
    }

    private func open(_ picture: AIPicture) {
        guard let chat else { return }
        NSWorkspace.shared.open(AIConversationStore.shared.url(of: picture, in: chat))
    }
}
