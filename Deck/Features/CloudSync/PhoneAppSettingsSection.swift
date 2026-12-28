// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Observation
import SwiftUI

/// Where Deck for iPhone and iPad is.
struct PhoneAppSettingsSection: View {
    /// The card in the history opens the code, too.
    @MainActor
    @Observable
    final class Code {
        static let shared = Code()
        var isShown = false
    }

    @State private var code = Code.shared

    var body: some View {
        SettingsSection {
            SettingsRow(
                title: NSLocalizedString("iPhone 和 iPad 版 Deck", comment: "The Deck app for iPhone and iPad"),
                subtitle: NSLocalizedString("在所有设备上使用剪贴板历史", comment: "Deck for iPhone and iPad: what it is good for"),
                showDivider: false
            ) {
                Button(NSLocalizedString("扫码下载", comment: "Deck for iPhone and iPad: button that shows the QR code of its page in the App Store")) {
                    code.isShown = true
                }
                .buttonStyle(SettingsButtonStyle())
                .fixedSize()
            }
        }
        .sheet(isPresented: $code.isShown) { PhoneAppCodeView { code.isShown = false } }
        // The window can close while the code is shown.
        .onDisappear { code.isShown = false }
    }
}

/// A code for the camera of the device that the app is for, and its link for one that is not at hand.
struct PhoneAppCodeView: View {
    let onClose: () -> Void
    @State private var copies = 0
    @State private var isCopied = false

    private static let side: CGFloat = 264
    private static let image = QRCodeViewModel.generateQRCode(from: DeckSupportLinks.phoneAppURL.absoluteString, hasIcon: true)

    var body: some View {
        VStack(spacing: 12) {
            QRCodeTile(image: Self.image, side: Self.side)

            Text(NSLocalizedString("使用相机扫描二维码，在 App Store 下载", comment: "Deck for iPhone and iPad: how to get it"))
                .font(.system(size: SettingsMetrics.subtitleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(DeckSupportLinks.phoneAppURL.absoluteString, forType: .string)
                    copies += 1
                } label: {
                    Label(
                        isCopied ? NSLocalizedString("已拷贝", comment: "Copied") : NSLocalizedString("拷贝链接", comment: "Copy a link"),
                        systemImage: isCopied ? "checkmark" : "link"
                    )
                }
                .buttonStyle(SettingsButtonStyle())

                SettingsMenuTrigger(entries: { SystemSharingService.menuEntries(for: DeckSupportLinks.phoneAppURL) }) { isOpen in
                    Label(NSLocalizedString("共享", comment: "Share a link"), systemImage: "square.and.arrow.up")
                        .font(.system(size: SettingsMetrics.titleFontSize, weight: .medium))
                        .foregroundStyle(SettingsColors.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(height: SettingsMetrics.controlHeight)
                        .background(
                            isOpen ? SettingsColors.controlPressed : SettingsColors.surfaceVariant,
                            in: RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous)
                        )
                }
                .fixedSize()
            }

            HStack(spacing: 8) {
                Button(NSLocalizedString("在 App Store 中查看", comment: "Deck for iPhone and iPad: button that opens its page")) {
                    NSWorkspace.shared.open(DeckSupportLinks.phoneAppURL)
                }
                .buttonStyle(SettingsButtonStyle())

                Button(NSLocalizedString("完成", comment: "Done"), action: onClose)
                    .buttonStyle(SettingsButtonStyle(role: .primary))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .task(id: copies) {
            guard copies > 0 else { return }
            isCopied = true
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { isCopied = false }
        }
        .frame(width: Self.side + 48)
        .padding(20)
        .settingsMenuHost()
    }
}
