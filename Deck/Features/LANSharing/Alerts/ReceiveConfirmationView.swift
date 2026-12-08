// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct ReceiveConfirmationView: View {
    let fromName: String
    let fromIP: String
    let preview: String
    let itemType: String  // Localized type label, e.g. text, image, file
    let onAccept: () -> Void
    let onReject: () -> Void

    @State private var remainingTime: Int = 30
    @State private var timer: Timer?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: iconName)
                .font(.system(size: 48))
                .foregroundStyle(.blue)

            Text("收到内容")
                .font(.headline)

            VStack(spacing: 4) {
                Text("来自 \(fromName)")
                    .font(.subheadline)
                Text(fromIP)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(itemType)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(preview)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(3)
                    .truncationMode(.tail)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.1))
                    .cornerRadius(6)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.caption)
                Text("\(remainingTime) 秒后自动拒绝")
                    .font(.caption)
            }
            .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("拒绝") {
                    timer?.invalidate()
                    onReject()
                }
                .buttonStyle(.bordered)

                Button("接收") {
                    timer?.invalidate()
                    onAccept()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 320)
        .onAppear {
            startTimer()
        }
        .onDisappear {
            timer?.invalidate()
        }
    }

    private var iconName: String {
        switch itemType {
        case NSLocalizedString("图片", comment: "Received item type"):
            return "photo"
        case NSLocalizedString("文件", comment: "Received item type"):
            return "doc"
        case NSLocalizedString("链接", comment: "Received item type"):
            return "link"
        default:
            return "doc.text"
        }
    }

    private func startTimer() {
        remainingTime = 30
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
            var shouldInvalidate = false
            MainActor.assumeIsolated {
                if remainingTime > 0 {
                    remainingTime -= 1
                } else {
                    shouldInvalidate = true
                    onReject()
                }
            }
            if shouldInvalidate {
                timer.invalidate()
            }
        }
        // Allow the system to coalesce wake-ups a bit.
        timer?.tolerance = 0.2
    }
}
