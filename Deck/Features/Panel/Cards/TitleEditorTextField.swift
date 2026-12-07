// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

final class TitleEditorTextField: NoSelectTextField {
    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        guard result, shouldMoveCursorToEnd else { return result }

        let existingLength = (stringValue as NSString).length
        guard existingLength > 0 else { return result }

        DispatchQueue.main.async { [weak self] in
            guard let self,
                  let editor = self.currentEditor() as? NSTextView,
                  !editor.hasMarkedText() else { return }
            editor.setSelectedRange(NSRange(location: existingLength, length: 0))
            editor.scrollRangeToVisible(NSRange(location: existingLength, length: 0))
        }

        return result
    }
}
