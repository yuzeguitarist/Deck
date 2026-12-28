// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct QRCodeOverlayContent: View {
    @Bindable var viewModel: QRCodeViewModel
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            // Enough to take the eye to the code, and still the same screen.
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)
            QRCodeCard(viewModel: viewModel)
                .shadow(color: .black.opacity(0.22), radius: 30, y: 14)
        }
    }
}

struct QRCodeCard: View {
    @Bindable var viewModel: QRCodeViewModel

    private static let cornerRadius: CGFloat = 28
    private static let inset: CGFloat = 12
    private static let codeSize: CGFloat = 264

    /// The address without what every address has.
    private func address(of url: URL) -> String {
        url.absoluteString.replacing(/^https?:\/\/(www\.)?/, with: "").replacing(/\/$/, with: "")
    }

    var body: some View {
        VStack(spacing: Const.space16) {
            QRCodeTile(image: viewModel.qrImage, side: Self.codeSize, cornerRadius: Self.cornerRadius - Self.inset, message: viewModel.qrErrorMessage)
            if let url = viewModel.url {
                VStack(spacing: 3) {
                    Text(viewModel.pageTitle.isEmpty ? (url.host ?? url.absoluteString) : viewModel.pageTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SettingsColors.textPrimary)
                        .lineLimit(2)
                    Text(address(of: url))
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .multilineTextAlignment(.center)
                .frame(width: Self.codeSize - Const.space16)
                .padding(.bottom, Const.space12)
            }
        }
        .padding(Self.inset)
        .modifier(PopupGlass(cornerRadius: Self.cornerRadius))
    }
}
