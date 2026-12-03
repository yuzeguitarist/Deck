// Copyright © 2024–2026 Yuze Pan. All rights reserved.

import SwiftUI

struct OrbitRingContainerView: View {
    @ObservedObject var coordinator: OrbitRingCoordinator
    let onDismiss: () -> Void

    var body: some View {
        OrbitRingView(viewModel: coordinator.appViewModel, onDismiss: onDismiss)
    }
}
