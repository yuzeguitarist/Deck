// Copyright © 2024–2026 Yuze Pan. All rights reserved.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct FullScreenBlurView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        if #available(macOS 12.0, *) {
            view.material = .fullScreenUI
        } else {
            view.material = .sidebar
        }
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
