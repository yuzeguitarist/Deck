// Copyright © 2024–2026 Yuze Pan. All rights reserved.

import AppKit
import Combine
import SwiftUI

final class MenuActionHandler: NSObject {
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
    }

    @objc func invoke(_ sender: Any?) {
        action()
    }
}
