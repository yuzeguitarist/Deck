// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIPermissionMode {
    var title: String {
        switch self {
        case .ask: return NSLocalizedString("每次询问", comment: "AI permission mode: ask before every change")
        case .auto: return NSLocalizedString("自动", comment: "AI permission mode: ask only before what cannot be undone")
        case .full: return NSLocalizedString("始终允许", comment: "AI permission mode: never ask")
        }
    }

    var explanation: String {
        switch self {
        case .ask: return NSLocalizedString("在更改任何内容前询问", comment: "AI permission mode: what asking every time means")
        case .auto: return NSLocalizedString("仅在操作无法撤销时询问", comment: "AI permission mode: what automatic means")
        case .full: return NSLocalizedString("执行所有操作而不询问", comment: "AI permission mode: what allowing everything means")
        }
    }
}
