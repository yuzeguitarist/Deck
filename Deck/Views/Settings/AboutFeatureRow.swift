// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

struct AboutFeatureRow: View {
    let icon: String
    let iconColor: Color
    let title: String
    let description: String
    var showDivider: Bool = true

    var body: some View {
        SettingsRow(title: title, subtitle: description, showDivider: showDivider)
    }
}
