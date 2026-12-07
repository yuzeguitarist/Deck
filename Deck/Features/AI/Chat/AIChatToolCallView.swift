// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Displays tool-call status text when AI is invoking tools.

import SwiftUI

struct AIChatToolCallView: View {
    let status: AIToolCallStatus

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            AIChatBreathingDot()

            Text(status.displayText)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
