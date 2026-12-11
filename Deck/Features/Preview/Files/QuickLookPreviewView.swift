// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import QuickLookUI

/// QuickLook preview for Office documents in the space preview panel.
struct QuickLookPreviewView: View {
    let filePath: String

    private var fileURL: URL {
        URL(fileURLWithPath: filePath)
    }

    private var fileName: String {
        fileURL.lastPathComponent
    }

    private var fileTypeLabel: String {
        fileURL.pathExtension.uppercased()
    }

    var body: some View {
        VStack(spacing: 0) {
            QuickLookPreviewRepresentable(fileURL: fileURL)
                .frame(minWidth: 100, minHeight: 150)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            quickLookToolbar
        }
    }

    private var quickLookToolbar: some View {
        HStack(spacing: Const.space16) {
            if !fileTypeLabel.isEmpty {
                Text(fileTypeLabel)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(fileName)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, Const.space12)
        .padding(.vertical, Const.space6)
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
            previewView.autostarts = true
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
