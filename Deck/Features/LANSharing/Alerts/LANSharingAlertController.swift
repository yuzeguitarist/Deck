// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

@MainActor
final class LANSharingAlertController {
    static let shared = LANSharingAlertController()

    private var window: NSWindow?

    private init() {}

    func showTOTPDisplay() {
        showAlert(content: TOTPDisplayView())
    }

    func showTOTPInput(peerName: String, onSubmit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        showAlert(content: TOTPInputView(peerName: peerName, onSubmit: { code in
            onSubmit(code)
            self.dismiss()
        }, onCancel: {
            onCancel()
            self.dismiss()
        }))
    }

    func showInvitationConfirmation(peerName: String, onAccept: @escaping () -> Void, onReject: @escaping () -> Void) {
        showAlert(content: InvitationConfirmationView(peerName: peerName, onAccept: {
            onAccept()
            self.dismiss()
        }, onReject: {
            onReject()
            self.dismiss()
        }))
    }

    func showPSKExchange(myPSK: String, peerIP: String, onSubmit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        showAlert(content: PSKExchangeView(myPSK: myPSK, peerIP: peerIP, onSubmit: { psk in
            onSubmit(psk)
            self.dismiss()
        }, onCancel: {
            onCancel()
            self.dismiss()
        }))
    }

    func showReceiveConfirmation(pending: PendingReceive, onAccept: @escaping () -> Void, onReject: @escaping () -> Void) {
        let itemType: String
        switch pending.item.itemType {
        case .text:
            itemType = NSLocalizedString("文本", comment: "Received item type")
        case .image:
            itemType = NSLocalizedString("图片", comment: "Received item type")
        case .file:
            itemType = NSLocalizedString("文件", comment: "Received item type")
        case .url:
            itemType = NSLocalizedString("链接", comment: "Received item type")
        case .richText:
            itemType = NSLocalizedString("富文本", comment: "Received item type")
        case .color:
            itemType = NSLocalizedString("颜色", comment: "Received item type")
        case .code:
            itemType = NSLocalizedString("代码", comment: "Received item type")
        }

        showAlert(content: ReceiveConfirmationView(
            fromName: pending.fromName,
            fromIP: pending.fromIP,
            preview: pending.preview,
            itemType: itemType,
            onAccept: {
                onAccept()
                self.dismiss()
            },
            onReject: {
                onReject()
                self.dismiss()
            }
        ))
    }

    func dismiss() {
        window?.close()
        window = nil
    }

    func configureWindowSharing() {
        window?.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
    }

    private func showAlert<Content: View>(content: Content) {
        dismiss()

        let hostingView = NSHostingView(rootView: content)
        hostingView.setFrameSize(hostingView.fittingSize)

        let window = NSPanel(
            contentRect: NSRect(origin: .zero, size: hostingView.fittingSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        window.contentView = hostingView
        window.isFloatingPanel = true
        window.level = .floating
        window.center()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = .windowBackgroundColor
        window.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.window = window
    }
}
