// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import PDFKit

/// Scrollable PDF preview showing all pages.
struct PDFPreviewView: View {
    let pdfPath: String
    @Binding var scaleMultiplier: CGFloat
    /// What lies over the ends of the pages.
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var onLook: (PreviewBarLook) -> Void = { _ in }

    @State private var firstPage: CGImage?
    @State private var pdfDocument: PDFDocument?
    @State private var loadedPDFPath: String?
    @State private var unreadablePath: String?

    var body: some View {
        ZStack {
            if let document = pdfDocument, loadedPDFPath == pdfPath {
                PDFKitRepresentable(
                    document: document,
                    documentID: pdfPath,
                    scaleMultiplier: $scaleMultiplier,
                    topInset: topInset,
                    bottomInset: bottomInset,
                    firstPage: firstPage,
                    onLook: onLook
                )
                .id(pdfPath)
                .frame(minWidth: 100, minHeight: 150)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            } else if unreadablePath == pdfPath {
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
        .task(id: pdfPath) {
            await loadPDFAsync(for: pdfPath)
        }
        .onDisappear {
            pdfDocument = nil
            loadedPDFPath = nil
        }
    }

    @MainActor
    private func loadPDFAsync(for path: String) async {
        if loadedPDFPath != path {
            pdfDocument = nil
            loadedPDFPath = nil
            scaleMultiplier = 1.0
        }

        let box = await Task.detached(priority: .userInitiated) {
            let document = PDFDocument(url: URL(fileURLWithPath: path))
            return UncheckedSendable((document: document, firstPage: document?.page(at: 0).flatMap(PDFPageLook.picture)))
        }.value

        guard !Task.isCancelled, pdfPath == path else { return }
        if let document = box.value.document {
            firstPage = box.value.firstPage
            pdfDocument = document
            loadedPDFPath = path
        } else {
            pdfDocument = nil
            loadedPDFPath = nil
            unreadablePath = path
        }
    }
}

// MARK: - PDFKit NSViewRepresentable

struct PDFKitRepresentable: NSViewRepresentable {
    let document: PDFDocument
    let documentID: String
    @Binding var scaleMultiplier: CGFloat
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var firstPage: CGImage?
    var onLook: (PreviewBarLook) -> Void = { _ in }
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
        // Pages reach the edges of the window. What lies between them is a shade darker.
        pdfView.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.92, alpha: 1)
        }
        pdfView.pageShadowsEnabled = false
        pdfView.pageBreakMargins = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        if let scrollView = pdfView.documentView?.enclosingScrollView {
            scrollView.scrollerStyle = .overlay
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
            // The bar would be cut off by the corner of the window.
            scrollView.scrollerInsets = NSEdgeInsets(top: max(topInset, PreviewChromeMetrics.cornerRadius / 2), left: 0, bottom: 0, right: 0)
        }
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

    static func dismantleNSView(_ pdfView: PDFView, coordinator: Coordinator) {
        coordinator.documentID = nil
        coordinator.initialScaleFactor = nil
        coordinator.look.stop()
        pdfView.document = nil
    }

    private func recordInitialScale(for pdfView: PDFView, context: Context) {
        let expectedDocumentID = documentID

        // After auto-scaling settles, record the initial scale; stale callbacks from a previously shown PDF are dropped.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard context.coordinator.documentID == expectedDocumentID else { return }

            let initialScale = pdfView.scaleFactor
            context.coordinator.initialScaleFactor = initialScale
            pdfView.autoScales = false
            context.coordinator.look.start(pdfView, firstPage: firstPage, onChange: onLook)
            onInitialScale?(initialScale)
        }
    }

    class Coordinator {
        var documentID: String?
        var initialScaleFactor: CGFloat?
        let look = PDFPageLook()
    }
}

struct PDFPreviewDemoView: View {
    @State private var scaleMultiplier: CGFloat = 1.0

    var body: some View {
        PDFPreviewView(pdfPath: "/tmp/example.pdf", scaleMultiplier: $scaleMultiplier)
            .frame(width: 480, height: 400)
    }
}
