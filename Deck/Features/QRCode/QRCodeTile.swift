// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A code on the white that a camera needs around it, also while the app is dark.
struct QRCodeTile: View {
    let image: NSImage?
    var side: CGFloat = 264
    var cornerRadius: CGFloat = SettingsMetrics.groupRadius
    /// What shows until there is a code, or instead of one.
    var message: String?

    /// With the module that the code brings along, enough for any camera.
    private static let edge: CGFloat = 12

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .interpolation(.high)
                    .resizable()
                    .padding(Self.edge)
                    .accessibilityLabel(NSLocalizedString("二维码", comment: "QR code"))
            } else if let message {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.black.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .padding(Const.space24)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: side, height: side)
        .background(.white, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
