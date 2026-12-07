// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIPermissionMode {
    var title: String {
        switch self {
        case .ask: return NSLocalizedString("每次都问", comment: "AI permission mode: ask before every change")
        case .auto: return NSLocalizedString("自动", comment: "AI permission mode: ask only before what cannot be undone")
        case .full: return NSLocalizedString("全部允许", comment: "AI permission mode: never ask")
        }
    }

    var explanation: String {
        switch self {
        case .ask: return NSLocalizedString("改动前都会问你", comment: "AI permission mode: what asking every time means")
        case .auto: return NSLocalizedString("无法撤销的操作才会问你", comment: "AI permission mode: what automatic means")
        case .full: return NSLocalizedString("不再询问", comment: "AI permission mode: what allowing everything means")
        }
    }
}
