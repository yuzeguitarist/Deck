// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Owns the final decision for one received item, including a dismissed prompt.
@MainActor
final class LANReceiveConfirmation {
    private var completion: ((Bool) -> Void)?

    init(_ completion: @escaping (Bool) -> Void) {
        self.completion = completion
    }

    func finish(accepted: Bool) {
        let completion = self.completion
        self.completion = nil
        completion?(accepted)
    }
}
