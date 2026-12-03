// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// TOTP verification sheet for secure LAN sharing

import SwiftUI
import Combine
import MultipeerConnectivity

struct TOTPVerificationSheet: View {
    let peer: PeerDevice
    let code: String?
    let onVerify: (String) -> Void
    let onCancel: () -> Void

    @State private var inputCode = ""
    @State private var timeRemaining = 20

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "key.fill")
                .font(.system(size: 48))
                .foregroundStyle(.orange)

            VStack(spacing: 4) {
                Text("安全验证")
                    .font(.title2)
                    .fontWeight(.semibold)
                Text(peer.displayName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let code = code {
                receiverView(code: code)
            } else {
                senderView
            }

            Button("取消") {
                onCancel()
                dismiss()
            }
            .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(width: 320)
        .onReceive(timer) { _ in
            if timeRemaining > 0 {
                timeRemaining -= 1
            } else {
                timeRemaining = 20
            }
        }
    }

    @ViewBuilder
    private func receiverView(code: String) -> some View {
        VStack(spacing: 16) {
            Text("请将以下验证码告知发送方")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                ForEach(Array(code.enumerated()), id: \.offset) { _, char in
                    Text(String(char))
                        .font(.system(size: 32, weight: .bold, design: .monospaced))
                        .frame(width: 36, height: 48)
                        .background(Color.gray.opacity(0.1))
                        .cornerRadius(8)
                }
            }

            HStack(spacing: 8) {
                ProgressView(value: Double(timeRemaining), total: 20)
                    .progressViewStyle(.linear)
                    .controlSize(.mini)
                    .frame(width: 180)

                Text("\(timeRemaining)s")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: 30)
            }

            Text("验证码每 20 秒更新一次")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Sender View (enters the code)

    private var senderView: some View {
        VStack(spacing: 16) {
            Text("请输入对方屏幕上显示的验证码")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { index in
                    let char = index < inputCode.count ? String(inputCode[inputCode.index(inputCode.startIndex, offsetBy: index)]) : ""

                    Text(char)
                        .font(.system(size: 24, weight: .semibold, design: .monospaced))
                        .frame(width: 36, height: 48)
                        .background(Color.gray.opacity(0.1))
                        .cornerRadius(8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(index == inputCode.count ? Color.accentColor : Color.clear, lineWidth: 2)
                        )
                }
            }

            // Hidden TextField used to capture input
            TextField("", text: $inputCode)
                .textFieldStyle(.plain)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .onChange(of: inputCode) { _, newValue in
                    // Digits only, up to 6
                    let filtered = newValue.filter { $0.isNumber }.prefix(6)
                    if String(filtered) != newValue {
                        inputCode = String(filtered)
                    }
                }

            Button("验证") {
                onVerify(inputCode)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .disabled(inputCode.count != 6)
            .keyboardShortcut(.return, modifiers: [])
        }
    }
}

#Preview("Receiver") {
    TOTPVerificationSheet(
        peer: PeerDevice(id: MCPeerID(displayName: "Jerry's Mac")),
        code: "123456",
        onVerify: { _ in },
        onCancel: {}
    )
}

#Preview("Sender") {
    TOTPVerificationSheet(
        peer: PeerDevice(id: MCPeerID(displayName: "Jerry's Mac")),
        code: nil,
        onVerify: { _ in },
        onCancel: {}
    )
}
