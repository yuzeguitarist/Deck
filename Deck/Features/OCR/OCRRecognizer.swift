// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Recognizes the text in one picture with Vision. It normally runs in the worker process (OCRWorker), so
/// that Vision's models and caches do not stay in Deck itself, with an in-process fallback when the worker
/// is unavailable. It does not log: the worker shares no log file with the app, and the app logs what comes
/// back.
nonisolated enum OCRRecognizer {
    typealias Settings = OCRWorkerMessage.Settings
    typealias Source = OCRWorkerMessage.Source
    typealias Outcome = OCRWorkerMessage.Outcome

    static func recognize(_ source: Source, settings: Settings) -> Outcome {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let imageSource: CGImageSource? = switch source {
        case .data(let data): CGImageSourceCreateWithData(data as CFData, options)
        case .file(let path): CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options)
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: settings.maxImageDimension,
        ]
        guard let imageSource, let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnailOptions as CFDictionary) else {
            return Outcome(problem: "could not read the picture")
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = settings.isFast ? .fast : .accurate
        request.usesLanguageCorrection = settings.usesLanguageCorrection
        if !settings.languages.isEmpty {
            request.recognitionLanguages = settings.languages
        }
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return Outcome(problem: "Vision error: \(error.localizedDescription)")
        }
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        return Outcome(text: text.isEmpty ? nil : text)
    }
}

extension OCRWorkerMessage.Settings {
    /// What the preferences ask for, made lighter while the Mac saves energy or runs hot.
    nonisolated static func current() -> Self {
        let thermal = ProcessInfo.processInfo.thermalState
        let constrained = ProcessInfo.processInfo.isLowPowerModeEnabled || thermal == .serious || thermal == .critical
        return Self(
            isFast: constrained || DeckUserDefaults.ocrRecognitionLevel.lowercased() == "fast",
            usesLanguageCorrection: constrained ? false : DeckUserDefaults.ocrUsesLanguageCorrection,
            languages: DeckUserDefaults.ocrRecognitionLanguages,
            maxImageDimension: constrained ? 2048 : 4096
        )
    }
}
