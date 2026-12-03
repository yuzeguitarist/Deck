// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Combine
import CoreGraphics
import Foundation

@MainActor
final class OrbitRingCoordinator: ObservableObject {
    let appViewModel = OrbitViewModel()

    func prepareForShow(at location: CGPoint, contextAppId: String?, excludingProcessIdentifier: pid_t? = nil) {
        _ = contextAppId
        appViewModel.refreshApps(excludingProcessIdentifier: excludingProcessIdentifier)
        appViewModel.setAnchorPosition(location)
    }
}
