// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.showAmbientBar.rawValue, defaultValue: true)
    static var showAmbientBar: Bool

    // MARK: - Layout Mode
    @UserDefault(key: PrefKey.layoutMode.rawValue, defaultValue: LayoutMode.horizontal.rawValue)
    static var layoutMode: Int

    @UserDefault(key: PrefKey.verticalPanelSide.rawValue, defaultValue: VerticalPanelSide.right.rawValue)
    static var verticalPanelSide: Int

    @UserDefault(key: PrefKey.usesCompactRows.rawValue, defaultValue: false)
    static var usesCompactRows: Bool

    // MARK: - Vim Navigation
    
    @UserDefault(key: PrefKey.vimNavigationEnabled.rawValue, defaultValue: false)
    static var vimNavigationEnabled: Bool

    @UserDefault(key: PrefKey.vimStartInInsertMode.rawValue, defaultValue: false)
    static var vimStartInInsertMode: Bool

    @UserDefault(
        key: PrefKey.vimVerticalDirection.rawValue,
        defaultValue: VimVerticalDirection.jDownKUp.rawValue
    )
    private static var vimVerticalDirectionRawValue: Int

    static var vimVerticalDirection: VimVerticalDirection {
        get { VimVerticalDirection(rawValue: vimVerticalDirectionRawValue) ?? .jDownKUp }
        set { vimVerticalDirectionRawValue = newValue.rawValue }
    }

    static var quickPasteNumberModifier: QuickPasteNumberModifier {
        get {
            guard let rawValue = UserDefaults.standard.string(forKey: PrefKey.quickPasteNumberModifier.rawValue),
                  let modifier = QuickPasteNumberModifier(rawValue: rawValue) else {
                return .command
            }
            return modifier
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: PrefKey.quickPasteNumberModifier.rawValue)
        }
    }

    static var queueQuickSelectAnchor: QueueQuickSelectAnchor {
        get {
            guard let rawValue = UserDefaults.standard.string(forKey: PrefKey.queueQuickSelectAnchor.rawValue),
                  let anchor = QueueQuickSelectAnchor(rawValue: rawValue) else {
                return .leftmost
            }
            return anchor
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: PrefKey.queueQuickSelectAnchor.rawValue)
        }
    }

    @UserDefault(key: PrefKey.horizontalPanelHeight.rawValue, defaultValue: Double(Const.windowHeight))
    static var horizontalPanelHeight: Double
}
