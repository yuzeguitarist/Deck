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
            UncheckedSendable(PDFDocument(url: URL(fileURLWithPath: path)))
        }.value

        guard !Task.isCancelled, pdfPath == path else { return }
        if let document = box.value {
            pdfDocument = document
            loadedPDFPath = path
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

    static func dismantleNSView(_ pdfView: PDFView, coordinator: Coordinator) {
        coordinator.documentID = nil
        coordinator.initialScaleFactor = nil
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
            onInitialScale?(initialScale)
        }
    }

    class Coordinator {
        var documentID: String?
        var initialScaleFactor: CGFloat?
    }
}

struct PDFPreviewDemoView: View {
    @State private var scaleMultiplier: CGFloat = 1.0

    var body: some View {
        PDFPreviewView(pdfPath: "/tmp/example.pdf", scaleMultiplier: $scaleMultiplier)
            .frame(width: 480, height: 400)
    }
}
