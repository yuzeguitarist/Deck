// Copyright © 2024–2026 Yuze Pan. All rights reserved.

import AppKit
import Combine
import SwiftUI

struct TagSelectionCapsule: View {
    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                Color.clear.glassEffect(.regular, in: .capsule)
            } else {
                Capsule()
                    .fill(.thinMaterial)
                    .overlay {
                        Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
