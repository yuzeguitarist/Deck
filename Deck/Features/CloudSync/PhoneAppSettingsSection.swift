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

/// A code for the camera of the device that the app is for, as large as the one that pairs two devices.
struct PhoneAppCodeView: View {
    let onClose: () -> Void

    private static let side: CGFloat = 240
    /// A camera needs a white edge of four modules.
    private static let edge: CGFloat = 24
    private static let image = QRCodeViewModel.generateQRCode(from: DeckSupportLinks.phoneAppURL.absoluteString)

    var body: some View {
        VStack(spacing: 12) {
            if let image = Self.image {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .padding(Self.edge)
                    .frame(width: Self.side, height: Self.side)
                    .background(.white, in: RoundedRectangle(cornerRadius: SettingsMetrics.groupRadius, style: .continuous))
                    .accessibilityLabel(NSLocalizedString("二维码", comment: "QR code"))
            }

            Text(NSLocalizedString("使用相机扫描二维码，在 App Store 下载", comment: "Deck for iPhone and iPad: how to get it"))
                .font(.system(size: SettingsMetrics.subtitleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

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
        .frame(width: Self.side + 32)
        .padding(20)
    }
}
