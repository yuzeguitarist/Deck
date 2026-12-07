// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct PSKExchangeView: View {
    let myPSK: String
    let peerIP: String
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var peerPSK = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "key.horizontal")
                .font(.system(size: 48))
                .foregroundStyle(.blue)

            Text("设备配对")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                Text("你的配对密钥")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Text(myPSK)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(myPSK, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background(Color.secondary.opacity(0.1))
                .cornerRadius(6)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("对方的配对密钥")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField("粘贴对方的密钥", text: $peerPSK)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .focused($isFocused)
            }

            Text("请与 \(peerIP) 的用户互换配对密钥")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Button("取消") {
                    onCancel()
                }
                .buttonStyle(.bordered)

                Button("配对") {
                    onSubmit(peerPSK)
                }
                .buttonStyle(.borderedProminent)
                .disabled(peerPSK.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 320)
        .onAppear {
            isFocused = true
        }
    }
}
