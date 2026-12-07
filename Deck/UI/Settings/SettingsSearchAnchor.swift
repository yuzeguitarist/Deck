// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Rows and section titles use their own title as a search anchor,
/// so an entry of the search index with the same title can scroll to them.
enum SettingsSearchAnchor {
    static func id(_ key: String) -> String {
        "settings-anchor:" + key
    }
}

private struct SettingsFlashAnchorKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// Anchor currently flashing
    var settingsFlashAnchor: String? {
        get { self[SettingsFlashAnchorKey.self] }
        set { self[SettingsFlashAnchorKey.self] = newValue }
    }
}

private struct SettingsAnchorModifier: ViewModifier {
    let key: String
    var cornerRadius: CGFloat = 8
    @Environment(\.settingsFlashAnchor) private var flashAnchor

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(SettingsColors.searchFlash)
                    .opacity(flashAnchor == key ? 1 : 0)
                    .animation(flashAnchor == key ? SettingsMotion.flashIn : SettingsMotion.flashOut, value: flashAnchor == key)
                    .allowsHitTesting(false)
            }
            .id(SettingsSearchAnchor.id(key))
    }
}

extension View {
    /// Lets settings search find this view and briefly highlights it after a jump.
    func settingsAnchor(_ key: String, cornerRadius: CGFloat = 8) -> some View {
        modifier(SettingsAnchorModifier(key: key, cornerRadius: cornerRadius))
    }
}
