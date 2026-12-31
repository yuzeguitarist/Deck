// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import QuickLookUI

/// What Quick Look shows of a file: documents, sound, archives and anything else.
struct QuickLookPreviewView: View {
    let filePath: String

    var body: some View {
        QuickLookPreviewRepresentable(fileURL: URL(fileURLWithPath: filePath))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
    }
}

private struct QuickLookPreviewRepresentable: NSViewRepresentable {
    let fileURL: URL

    func makeNSView(context: Context) -> NSView {
        QuickLookContainerView(fileURL: fileURL)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? QuickLookContainerView)?.update(fileURL: fileURL)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? QuickLookContainerView)?.teardown()
    }
}

private final class QuickLookContainerView: NSView {
    private var previewView: QLPreviewView?
    private let placeholderLabel = NSTextField(labelWithString: NSLocalizedString("Unable to preview this file", comment: "QuickLook fallback"))

    init(fileURL: URL) {
        super.init(frame: .zero)
        wantsLayer = true
        setup(for: fileURL)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(fileURL: URL) {
        if previewView == nil {
            setup(for: fileURL)
            return
        }
        let currentURL = previewView?.previewItem?.previewItemURL
        if currentURL != fileURL {
            previewView?.previewItem = fileURL as NSURL
            previewView?.refreshPreviewItem()
        }
    }

    func teardown() {
        previewView?.previewItem = nil
        previewView?.close()
        previewView?.removeFromSuperview()
        previewView = nil
    }

    private func setup(for fileURL: URL) {
        if let previewView = QLPreviewView(frame: .zero, style: .normal) {
            self.previewView = previewView
            // The preview follows the selection, so nothing may play by itself.
            previewView.autostarts = false
            previewView.shouldCloseWithWindow = false
            previewView.wantsLayer = true
            previewView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            previewView.previewItem = fileURL as NSURL

            addSubview(previewView)
            previewView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                previewView.leadingAnchor.constraint(equalTo: leadingAnchor),
                previewView.trailingAnchor.constraint(equalTo: trailingAnchor),
                previewView.topAnchor.constraint(equalTo: topAnchor),
                previewView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        } else {
            placeholderLabel.alignment = .center
            placeholderLabel.textColor = .secondaryLabelColor
            placeholderLabel.font = NSFont.systemFont(ofSize: 12)
            addSubview(placeholderLabel)
            placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                placeholderLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
                placeholderLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }
    }
}
