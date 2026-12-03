// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation
import UniformTypeIdentifiers
import QuickLookThumbnailing
import PDFKit
import ImageIO

extension ClipboardItem {
    func smartAnalysisTaskKey(instantCalculationEnabled: Bool) -> SmartAnalysisTaskKey {
        SmartAnalysisTaskKey(
            uniqueId: uniqueId,
            searchTextVersion: searchTextVersion,
            instantCalculationEnabled: instantCalculationEnabled
        )
    }
    
    func displayDescription() -> String {
        switch itemType {
        case .image:
            if let size = imageSize() {
                return "\(Int(size.width)) × \(Int(size.height))"
            }
            return NSLocalizedString("图片", comment: "Clipboard item description: image")
        case .text, .richText, .code:
            let formatted = DeckFormatters.decimalNumber().string(from: NSNumber(value: contentLength)) ?? "\(contentLength)"
            return String(
                format: NSLocalizedString("%@ 个字符", comment: "Clipboard item description: character count"),
                formatted
            )
        case .file:
            guard let paths = filePaths else {
                return NSLocalizedString("文件", comment: "Clipboard item description: file")
            }
            if paths.count > 1 {
                return String(
                    format: NSLocalizedString("%d 个文件", comment: "Clipboard item description: file count"),
                    paths.count
                )
            }
            let firstPath = Self.normalizeFilePath(paths.first ?? "")
            return URL(fileURLWithPath: firstPath).lastPathComponent
        case .url:
            return String(data: data, encoding: .utf8) ?? NSLocalizedString("链接", comment: "Clipboard item description: url")
        case .color:
            return String(data: data, encoding: .utf8) ?? NSLocalizedString("颜色", comment: "Clipboard item description: color")
        }
    }
    
    func previewText(maxCharacters: Int = Const.maxPreviewBodyLength) -> (text: String, isTruncated: Bool) {
        let lengthHint: Int
        switch itemType {
        case .text, .richText, .code, .url, .color:
            lengthHint = contentLength
        default:
            lengthHint = searchText.count
        }
        guard lengthHint > maxCharacters else {
            return (searchText, false)
        }
        return (String(searchText.prefix(maxCharacters)) + "\n...", true)
    }
    
    // MARK: - History image thumbnails

    var smartAnalysis: SmartTextService.DetectionResult {
        analysisLock.lock()
        if let cachedSmartAnalysis {
            analysisLock.unlock()
            return cachedSmartAnalysis
        }
        analysisLock.unlock()

        let result = SmartTextService.shared.analyze(analysisSample)
        analysisLock.lock()
        cachedSmartAnalysis = result
        analysisLock.unlock()
        return result
    }
    
    var detectedCodeLanguage: SmartTextService.CodeLanguage? {
        smartAnalysis.codeLanguage
    }

    /// Lightweight code-language signal for ranking paths.
    ///
    /// Context-aware ordering only needs a small language bonus, so avoid the full
    /// `smartAnalysis` pipeline (email/URL/phone/JWT detectors) during panel open.
    var contextAwareCodeLanguage: SmartTextService.CodeLanguage? {
        analysisLock.lock()
        if let cachedSmartAnalysis {
            let language = cachedSmartAnalysis.codeLanguage
            analysisLock.unlock()
            return language
        }
        if contextAwareCodeLanguageChecked {
            let language = cachedContextAwareCodeLanguage
            analysisLock.unlock()
            return language
        }
        analysisLock.unlock()

        guard itemType == .text || itemType == .richText || itemType == .code else {
            analysisLock.lock()
            cachedContextAwareCodeLanguage = nil
            contextAwareCodeLanguageChecked = true
            analysisLock.unlock()
            return nil
        }

        let sample = Self.sampleText(searchText, maxLength: 2_048)
        let language = SmartTextService.shared.detectCodeLanguage(in: sample)

        analysisLock.lock()
        cachedContextAwareCodeLanguage = language
        contextAwareCodeLanguageChecked = true
        analysisLock.unlock()
        return language
    }
    
    var isMarkdown: Bool {
        analysisLock.lock()
        if let cachedIsMarkdown {
            analysisLock.unlock()
            return cachedIsMarkdown
        }
        analysisLock.unlock()

        let detected = SmartTextService.shared.isMarkdown(analysisSample)
        analysisLock.lock()
        cachedIsMarkdown = detected
        analysisLock.unlock()
        return detected
    }

    var calculationResult: SmartTextService.CalculationResult? {
        guard DeckUserDefaults.instantCalculation else {
            return nil
        }
        analysisLock.lock()
        if calculationResultChecked {
            let cached = cachedCalculationResult
            analysisLock.unlock()
            return cached
        }
        analysisLock.unlock()
        // Only text of a suitable length is evaluated
        guard itemType == .text || itemType == .code else {
            analysisLock.lock()
            calculationResultChecked = true
            analysisLock.unlock()
            return nil
        }
        let result = SmartTextService.shared.detectAndCalculate(searchText)
        analysisLock.lock()
        cachedCalculationResult = result
        calculationResultChecked = true
        analysisLock.unlock()
        return result
    }

    var hasSmartContent: Bool {
        let analysis = smartAnalysis
        return !analysis.emails.isEmpty ||
               !analysis.urls.isEmpty ||
               !analysis.phones.isEmpty ||
               !analysis.ipAddresses.isEmpty ||
               analysis.codeLanguage != nil ||
               analysis.jwt != nil ||
               isMarkdown ||
               calculationResult != nil
    }
}
