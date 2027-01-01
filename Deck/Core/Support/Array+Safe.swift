// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension Array {
    subscript(safe index: Int) -> Element? {
        guard index >= 0 && index < count else { return nil }
        return self[index]
    }
}
