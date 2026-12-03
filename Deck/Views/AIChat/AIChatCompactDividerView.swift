// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Minimal divider shown after automatic context compaction.

import SwiftUI

struct AIChatCompactDividerView: View {
    var body: some View {
        HStack(spacing: 8) {
            line
            Text("已压缩对话上下文")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            line
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
    }

    private var line: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(maxWidth: .infinity)
            .frame(height: 0.5)
    }
}
