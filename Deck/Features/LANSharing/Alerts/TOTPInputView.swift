// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct TOTPInputView: View {
    let peerName: String
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var code = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield")
                .font(.system(size: 48))
                .foregroundStyle(.blue)

            Text("安全验证")
                .font(.headline)

            Text("请输入 \(peerName) 显示的验证码")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            TextField("000000", text: $code)
                .font(.system(size: 24, weight: .medium, design: .monospaced))
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .focused($isFocused)
                .onChange(of: code) { _, newValue in
                    // Digits only, at most 6
                    let filtered = newValue.filter { $0.isNumber }
                    if filtered.count <= 6 {
                        code = filtered
                    } else {
                        code = String(filtered.prefix(6))
                    }
                }
                .onSubmit {
                    if code.count == 6 {
                        onSubmit(code)
                    }
                }

            HStack(spacing: 12) {
                Button("取消") {
                    onCancel()
                }
                .buttonStyle(.bordered)

                Button("验证") {
                    onSubmit(code)
                }
                .buttonStyle(.borderedProminent)
                .disabled(code.count != 6)
            }
        }
        .padding(24)
        .frame(width: 300)
        .onAppear {
            isFocused = true
        }
    }
}
