// Copyright © 2024–2026 Yuze Pan. All rights reserved.

import AppKit
import Combine
import SwiftUI

enum TagSelectionBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}
