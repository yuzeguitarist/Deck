// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct TOTPDisplayView: View {
    @State private var multipeerService = MultipeerService.shared
    @State private var remainingTime: Int = 20
    @State private var timer: Timer?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield")
                .font(.system(size: 48))
                .foregroundStyle(.blue)

            Text("安全验证")
                .font(.headline)

            Text("请将以下验证码告知对方")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if let code = multipeerService.currentTOTPCode {
                Text(code)
                    .font(.system(size: 36, weight: .bold, design: .monospaced))
                    .tracking(8)
                    .padding(.vertical, 8)

                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.caption)
                    Text("\(remainingTime) 秒后刷新")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            } else {
                Text("等待验证...")
                    .foregroundStyle(.secondary)
            }

            Button("取消") {
                multipeerService.cancelVerification()
                LANSharingAlertController.shared.dismiss()
            }
            .buttonStyle(.bordered)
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
        remainingTime = 20
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                if remainingTime > 0 {
                    remainingTime -= 1
                } else {
                    remainingTime = 20
                }
            }
        }
        // Allow the system to coalesce wake-ups a bit.
        timer?.tolerance = 0.2
    }
}
