// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct InvitationConfirmationView: View {
    let peerName: String
    let onAccept: () -> Void
    let onReject: () -> Void

    @State private var remainingTime: Int = 30
    @State private var timer: Timer?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.badge.plus")
                .font(.system(size: 48))
                .foregroundStyle(.blue)

            Text("连接请求")
                .font(.headline)

            Text("\(peerName) 想要与你建立连接")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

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

                Button("接受") {
                    timer?.invalidate()
                    onAccept()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 280)
        .onAppear {
            startTimer()
        }
        .onDisappear {
            timer?.invalidate()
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
