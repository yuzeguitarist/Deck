// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

enum OCRRecognitionLevel: String, CaseIterable, Identifiable {
    case accurate = "accurate"
    case fast = "fast"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .accurate: return NSLocalizedString("高精度", comment: "OCR recognition level: Accurate")
        case .fast: return NSLocalizedString("快速", comment: "OCR recognition level: Fast")
        }
    }

    static func from(_ value: String) -> OCRRecognitionLevel {
        OCRRecognitionLevel(rawValue: value.lowercased()) ?? .accurate
    }
}
