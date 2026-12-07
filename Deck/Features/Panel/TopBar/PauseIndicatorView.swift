// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

struct PauseIndicatorView: View {
    @State private var remainingTime: String = ""

    var body: some View {
        Button {
            ClipboardService.shared.resumeRecording()
        } label: {
            HStack(spacing: Const.space4) {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)

                if !remainingTime.isEmpty {
                    Text(remainingTime)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text("已暂停")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Const.space8)
            .padding(.vertical, Const.space4)
            .background {
                Capsule()
                    .fill(Color.orange.opacity(0.15))
            }
        }
        .buttonStyle(.plain)
        .deckPanelTooltip(String(localized: "点击恢复记录"), placement: .top)
        .onAppear {
            updateRemainingTime()
        }
        .task {
            // Only tick when there is an end time; indefinite pause doesn't need periodic wakeups.
            guard ClipboardService.shared.pauseEndTime != nil else { return }
            while !Task.isCancelled, ClipboardService.shared.pauseEndTime != nil {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                updateRemainingTime()
            }
        }
    }

    private func updateRemainingTime() {
        guard let endTime = ClipboardService.shared.pauseEndTime else {
            remainingTime = ""
            return
        }

        let interval = endTime.timeIntervalSinceNow
        if interval <= 0 {
            remainingTime = ""
            return
        }

        let minutes = Int(interval) / 60
        let seconds = Int(interval) % 60

        if minutes > 0 {
            remainingTime = "\(minutes):\(String(format: "%02d", seconds))"
        } else {
            remainingTime = "\(seconds)s"
        }
    }
}
