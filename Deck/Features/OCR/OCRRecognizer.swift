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

    /// Text of a larger picture is still readable at this size, in pixels.
    private static let maxPictureSize = 4096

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
            kCGImageSourceThumbnailMaxPixelSize: maxPictureSize,
        ]
        guard let imageSource, let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnailOptions as CFDictionary) else {
            return Outcome(problem: "could not read the picture")
        }
        let request = VNRecognizeTextRequest()
        // The fast level knows no Chinese, Japanese or Korean and answers with wrong letters.
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = settings.usesLanguageCorrection
        // Without this, Vision reads every picture as text in the first language.
        request.automaticallyDetectsLanguage = true
        do {
            request.recognitionLanguages = settings.languages.isEmpty ? try systemLanguages(for: request) : settings.languages
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return Outcome(problem: "Vision error: \(error.localizedDescription)")
        }
        let lines = (request.results ?? []).compactMap { line in
            line.topCandidates(1).first.map { text in
                RecognizedLine(text.string) { range in
                    let box = (try? text.boundingBox(for: range))?.boundingBox ?? line.boundingBox
                    return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
                }
            }
        }
        return Outcome(lines: lines.filter { !$0.box.isNull })
    }

    private static func systemLanguages(for request: VNRecognizeTextRequest) throws -> [String] {
        let supported = try request.supportedRecognitionLanguages()
        return Locale.preferredLanguages.compactMap { Bundle.preferredLocalizations(from: supported, forPreferences: [$0]).first }
    }
}

extension OCRWorkerMessage.Settings {
    /// What the preferences ask for. The text stays in the history, so it is the same whatever state the Mac is in.
    nonisolated static func current() -> Self {
        Self(usesLanguageCorrection: DeckUserDefaults.ocrUsesLanguageCorrection, languages: DeckUserDefaults.ocrRecognitionLanguages)
    }
}
