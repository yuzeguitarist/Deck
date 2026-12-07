// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit
import Carbon

enum HorizontalCardRemovalAnimation {
    static let blurDuration: TimeInterval = 0.09
    static let fadeDelay: TimeInterval = 0.075
    static let fadeDuration: TimeInterval = 0.20
    static let widthDelay: TimeInterval = 0.15
    static let widthDuration: TimeInterval = 0.32
    static let commitDelay: TimeInterval = widthDelay + widthDuration + 0.02

    static let blur = Animation.easeIn(duration: blurDuration)
    static let fade = Animation.easeIn(duration: fadeDuration)
    static let width = Animation.timingCurve(0.2, 0, 0, 1, duration: widthDuration)
}
