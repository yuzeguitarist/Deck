// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import PDFKit

/// Scrollable PDF preview showing all pages.
struct PDFPreviewView: View {
    let pdfPath: String
    @Binding var scaleMultiplier: CGFloat

    @State private var pdfDocument: PDFDocument?
    @State private var loadedPDFPath: String?

    var body: some View {
        ZStack {
            if let document = pdfDocument, loadedPDFPath == pdfPath {
                PDFKitRepresentable(
                    document: document,
                    documentID: pdfPath,
                    scaleMultiplier: $scaleMultiplier
                )
                .id(pdfPath)
                .frame(minWidth: 100, minHeight: 150)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            } else {
                VStack(spacing: Const.space12) {
                    Image(systemName: "doc.text.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    Text("无法加载 PDF")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            loadPDF()
        }
        .onChange(of: pdfPath) { _, _ in
            loadPDF(resetScale: true)
        }
    }

    private func loadPDF(resetScale: Bool = false) {
        if resetScale {
            pdfDocument = nil
            loadedPDFPath = nil
            scaleMultiplier = 1.0
        }

        let url = URL(fileURLWithPath: pdfPath)
        if let document = PDFDocument(url: url) {
            pdfDocument = document
            loadedPDFPath = pdfPath
        } else {
            pdfDocument = nil
            loadedPDFPath = nil
        }
    }
}

// MARK: - PDFKit NSViewRepresentable

struct PDFKitRepresentable: NSViewRepresentable {
    let document: PDFDocument
    let documentID: String
    @Binding var scaleMultiplier: CGFloat
    var onInitialScale: ((CGFloat) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.document = document
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.backgroundColor = NSColor.windowBackgroundColor
        pdfView.pageShadowsEnabled = true
        context.coordinator.documentID = documentID

        recordInitialScale(for: pdfView, context: context)

        return pdfView
    }

    func updateNSView(_ pdfView: PDFView, context: Context) {
        if context.coordinator.documentID != documentID {
            context.coordinator.documentID = documentID
            context.coordinator.initialScaleFactor = nil
            pdfView.document = document
            pdfView.autoScales = true
            pdfView.goToFirstPage(nil)
            recordInitialScale(for: pdfView, context: context)
            return
        }

        guard let initialScale = context.coordinator.initialScaleFactor else { return }

        let targetScale = initialScale * scaleMultiplier
        if abs(pdfView.scaleFactor - targetScale) > 0.001 {
            pdfView.scaleFactor = targetScale
        }
    }

    private func recordInitialScale(for pdfView: PDFView, context: Context) {
        let expectedDocumentID = documentID

        // After auto-scaling settles, record the initial scale; stale callbacks from a previously shown PDF are dropped.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard context.coordinator.documentID == expectedDocumentID else { return }

            let initialScale = pdfView.scaleFactor
            context.coordinator.initialScaleFactor = initialScale
            pdfView.autoScales = false
            onInitialScale?(initialScale)
        }
    }

    class Coordinator {
        var documentID: String?
        var initialScaleFactor: CGFloat?
    }
}

// MARK: - PDF Card Thumbnail View

struct PDFThumbnailView: View {
    let item: ClipboardItem
    let isHorizontalLayout: Bool

    @State private var thumbnail: NSImage?
    @State private var isLoading = true
    @State private var requestedThumbnailSize: CGSize = .zero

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

                PDFCardFooterOverlay()
                    .frame(maxWidth: .infinity)
                    .frame(height: footerOverlayHeight(for: containerSize))
                    .allowsHitTesting(false)

                Text(fileName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Const.space12)
                    .padding(.bottom, Const.space8)
                    .frame(maxWidth: .infinity, alignment: .center)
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

    private func footerOverlayHeight(for size: CGSize) -> CGFloat {
        min(57, max(55, size.height * 0.17))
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

private struct PDFCardFooterOverlay: View {
    @Environment(\.colorScheme) private var colorScheme

    private var tint: Color {
        colorScheme == .dark ? Color.black : Color(nsColor: .windowBackgroundColor)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            WithinWindowBlurView(material: .headerView)
                .mask(footerMask)

            tintOverlay
        }
    }

    private var footerMask: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: .black.opacity(0.10), location: 0.22),
                .init(color: .black.opacity(0.48), location: 0.50),
                .init(color: .black.opacity(0.92), location: 0.74),
                .init(color: .black, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var tintOverlay: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: tint.opacity(colorScheme == .dark ? 0.06 : 0.04), location: 0.30),
                .init(color: tint.opacity(colorScheme == .dark ? 0.30 : 0.24), location: 0.58),
                .init(color: tint.opacity(colorScheme == .dark ? 0.70 : 0.78), location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

#Preview {
    PDFPreviewDemoView()
}

private struct PDFPreviewDemoView: View {
    @State private var scaleMultiplier: CGFloat = 1.0

    var body: some View {
        PDFPreviewView(pdfPath: "/tmp/example.pdf", scaleMultiplier: $scaleMultiplier)
            .frame(width: 480, height: 400)
    }
}
