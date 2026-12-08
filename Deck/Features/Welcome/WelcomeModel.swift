// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The steps of the first-launch guide and what the person chose in them.
@MainActor
@Observable
final class WelcomeModel {
    enum Step: CaseIterable {
        case welcome
        case setup
        case permission
        case migration
        case ready
    }

    private(set) var step = Step.welcome
    /// Suggested on the first launch; they count once the person goes on.
    var opensAtLogin = true
    var staysActive = true
    private(set) var isPermissionGranted = AccessibilityPermission.isGranted

    @ObservationIgnored let migration = ClipboardMigration.shared
    @ObservationIgnored var onFinish: () -> Void = {}

    /// Steps that have nothing to do on this Mac are left out.
    private func isNeeded(_ step: Step) -> Bool {
        switch step {
        case .welcome, .setup, .ready:
            return true
        case .permission:
            return !AccessibilityPermission.isGranted
        case .migration:
            return !migration.detectedSources.isEmpty
        }
    }

    var previous: Step? {
        let steps = Step.allCases
        guard let index = steps.firstIndex(of: step), step != .ready else { return nil }
        return steps[..<index].last(where: isNeeded)
    }

    func next() {
        if step == .setup {
            LaunchAtLogin.set(opensAtLogin)
            BackgroundActivity.isOn = staysActive
        }
        AccessibilityGuide.shared.stop()
        let steps = Step.allCases
        guard let index = steps.firstIndex(of: step), let next = steps[(index + 1)...].first(where: isNeeded) else { return onFinish() }
        go(to: next)
    }

    func back() {
        AccessibilityGuide.shared.stop()
        if let previous { go(to: previous) }
    }

    private func go(to step: Step) {
        withAnimation(.smooth(duration: 0.45)) { self.step = step }
    }

    /// Opens System Settings, with Deck's icon flying there from `icon`, and goes on when the permission is there.
    func askForPermission(from icon: CGRect?) {
        AccessibilityGuide.shared.start(from: icon) { [weak self] in
            guard let self else { return }
            withAnimation(.smooth) { self.isPermissionGranted = true }
            WelcomeWindowController.shared.show()
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                if self.step == .permission { self.next() }
            }
        }
    }

    #if DEBUG
    func show(_ step: Step, isPermissionGranted: Bool = false) {
        self.step = step
        self.isPermissionGranted = isPermissionGranted
    }
    #endif
}
