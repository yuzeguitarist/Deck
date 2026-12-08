// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// A panel whose glass is as clear without the keyboard as with it. In any other window the system
/// draws glass grey and flat as soon as the keyboard is somewhere else.
class ClearGlassPanel: NSPanel {
    @objc(hasKeyAppearance) var isDrawnAsKey: Bool { true }
}
