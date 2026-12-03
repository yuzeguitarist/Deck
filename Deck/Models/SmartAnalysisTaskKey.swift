// Copyright © 2024–2026 Yuze Pan. All rights reserved.

import AppKit
import Observation
import UniformTypeIdentifiers
import QuickLookThumbnailing
import PDFKit
import ImageIO

struct SmartAnalysisTaskKey: Hashable, Sendable {
    let uniqueId: String
    let searchTextVersion: UInt64
    let instantCalculationEnabled: Bool
}
