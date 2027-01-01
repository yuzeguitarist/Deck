// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension MainWindowController: PreviewOwner {
    var hasKeyboard: Bool { true }

    func previewFrame(for size: CGSize, beside window: NSWindow) -> CGRect {
        let panel = window.frame
        let x: CGFloat
        let y: CGFloat
        if vm.layoutMode == .vertical {
            if vm.verticalPanelSide == .left {
                x = panel.maxX + 10
            } else {
                x = panel.minX - size.width - 10
            }
            y = panel.midY - size.height / 2
        } else {
            x = panel.midX - size.width / 2
            y = panel.maxY - 10
        }
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    func copyOrigin(of item: ClipboardItem) -> ClipboardService.CopyOrigin { .history }

    func openElsewhere(_ open: @escaping () -> Void) {
        setPresented(false, animated: true, open)
    }

    func showQRCode(of url: URL) {
        QRCodeWindowController.shared.show(url: url, relativeTo: window)
    }
}
