// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

enum VimVerticalDirection: Int, CaseIterable, Identifiable {
    case jDownKUp = 0
    case jUpKDown = 1

    var id: Int { rawValue }
}
