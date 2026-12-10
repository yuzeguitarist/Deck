// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents
import Foundation

enum AppIntentSecurityError: Error, CustomLocalizedStringResourceConvertible {
    case authenticationRequired

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .authenticationRequired:
            return "安全模式已开启，需要身份验证才能访问剪贴板历史。"
        }
    }
}

/// Central Security Mode authentication gate for all Shortcuts / App Intents (D14).
@MainActor
enum AppIntentSecurityGate {
    static func requireAccess(
        reason: String = NSLocalizedString("验证身份以允许快捷指令访问剪贴板历史", comment: "App Intent auth reason")
    ) async throws {
        guard DeckUserDefaults.securityModeEnabled else { return }
        guard await SecurityService.shared.authenticate(reason: reason) else {
            throw AppIntentSecurityError.authenticationRequired
        }
    }

    /// Passive entity suggestions must never leak protected history or pop unexpected prompts.
    static var canExposeSuggestions: Bool {
        !DeckUserDefaults.securityModeEnabled || SecurityService.shared.isRecentlyAuthenticated
    }
}
