// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct PDFThumbnailView: View {
    let item: ClipboardItem
    let isHorizontalLayout: Bool

    @State private var thumbnail: NSImage?
    @State private var isLoading = true
    @State private var requestedThumbnailSize: CGSize = .zero
    @Environment(\.colorScheme) private var colorScheme

    /// The name, the space below it, and the way that the blur needs to begin unseen.
    private static let footerHeight: CGFloat = 40

    var body: some View {
        Group {
            if isHorizontalLayout {
                horizontalFirstPagePreview
            } else {
                compactThumbnailPreview
            }
        }
    }

    private var horizontalFirstPagePreview: some View {
        GeometryReader { proxy in
            let containerSize = proxy.size

            ZStack(alignment: .bottom) {
                horizontalPageVisual(in: containerSize)

                ProgressiveBlur(edge: .bottom)
                    .frame(height: Self.footerHeight)

                Text(fileName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Const.space12)
                    .padding(.bottom, Const.space8)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .environment(\.colorScheme, isFooterDark(in: containerSize) ? .dark : .light)
            }
            .frame(width: containerSize.width, height: containerSize.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipped()
            .onAppear {
                loadThumbnail(size: horizontalThumbnailRequestSize(for: containerSize))
            }
            .onChange(of: containerSize) { _, newSize in
                loadThumbnail(size: horizontalThumbnailRequestSize(for: newSize))
            }
            .onDisappear {
                thumbnail = nil
                requestedThumbnailSize = .zero
            }
        }
    }

    @ViewBuilder
    private func horizontalPageVisual(in size: CGSize) -> some View {
        if let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipped()
        } else {
            placeholderVisual(iconSize: 42)
                .frame(width: size.width, height: size.height)
        }
    }

    private var compactThumbnailPreview: some View {
        VStack(spacing: Const.space4) {
            ZStack {
                if let thumbnail = thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: Const.smallRadius))
                } else if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    placeholderVisual(iconSize: 48)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Text(fileName)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.bottom, Const.space8)
        }
        .padding(Const.space8)
        .onAppear {
            loadThumbnail(size: CGSize(width: 240, height: 240))
        }
        .onDisappear {
            thumbnail = nil
            requestedThumbnailSize = .zero
        }
    }

    private var fileName: String {
        guard let path = item.firstPDFPath else {
            return "PDF"
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    @ViewBuilder
    private func placeholderVisual(iconSize: CGFloat) -> some View {
        if let path = item.firstPDFPath {
            HistoryFileIcon(path: path) {
                Image(systemName: "doc.text")
                    .font(.system(size: iconSize * 0.7))
            }
            .aspectRatio(contentMode: .fit)
            .frame(width: iconSize, height: iconSize)
            .foregroundStyle(.secondary)
        } else {
            Image(systemName: "doc.text")
                .font(.system(size: iconSize * 0.7))
                .foregroundStyle(.secondary)
        }
    }

    /// Whether the name lies on something dark. Pages are most often white, whatever the look of the app.
    private func isFooterDark(in size: CGSize) -> Bool {
        let page = thumbnail?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let brightness = page.flatMap { page in
            let scale = max(size.width / CGFloat(page.width), size.height / CGFloat(page.height))
            let shown = CGSize(width: CGFloat(page.width) * scale, height: CGFloat(page.height) * scale)
            return PictureBrightness.average(
                in: CGRect(x: 0, y: size.height - Self.footerHeight / 2, width: size.width, height: Self.footerHeight / 2),
                of: [(page, CGRect(x: (size.width - shown.width) / 2, y: 0, width: shown.width, height: shown.height))], over: 1
            )
        }
        return BackdropAppearanceClassifier.resolveDark(mode: .system, currentDark: nil, systemDark: colorScheme == .dark, luma: brightness)
    }

    private func horizontalThumbnailRequestSize(for size: CGSize) -> CGSize {
        CGSize(
            width: max(280, ceil(size.width)),
            height: max(420, ceil(size.height * 1.7))
        )
    }

    private func loadThumbnail(size: CGSize) {
        let requestSize = normalizedThumbnailRequestSize(size)
        guard requestedThumbnailSize != requestSize || thumbnail == nil else { return }

        if let cached = item.cachedPDFThumbnailImage(minimumSize: requestSize) {
            thumbnail = cached
            isLoading = false
            requestedThumbnailSize = requestSize
            return
        }

        requestedThumbnailSize = requestSize
        isLoading = true
        item.pdfThumbnail(size: requestSize) { image in
            guard requestedThumbnailSize == requestSize else { return }
            thumbnail = image
            isLoading = false
        }
    }

    private func normalizedThumbnailRequestSize(_ size: CGSize) -> CGSize {
        CGSize(
            width: max(1, ceil(size.width)),
            height: max(1, ceil(size.height))
        )
    }
}

#Preview {
    PDFPreviewDemoView()
}
