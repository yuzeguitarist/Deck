// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension String {
    /// The same text in Swift's own storage.
    ///
    /// A string that AppKit made of text other than ASCII answers every question about a character with a
    /// call of its own, which makes a pass over a long text many times slower.
    nonisolated var inNativeStorage: String {
        if isContiguousUTF8 { return self }
        // A text with half a surrogate pair has no UTF-8 and stays as it is.
        guard let bytes = (self as NSString).data(using: String.Encoding.utf8.rawValue) else { return self }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Up to the first `maxCharacters` Swift characters in native UTF-8 storage without copying a longer suffix.
    nonisolated func nativePrefix(_ maxCharacters: Int) -> String {
        guard maxCharacters > 0 else { return "" }
        if isContiguousUTF8 {
            if let end = index(startIndex, offsetBy: maxCharacters, limitedBy: endIndex), end != endIndex {
                return String(self[..<end])
            }
            return self
        }
        if let end = index(startIndex, offsetBy: maxCharacters, limitedBy: endIndex), end != endIndex {
            return String(self[..<end]).inNativeStorage
        }
        return inNativeStorage
    }
}
