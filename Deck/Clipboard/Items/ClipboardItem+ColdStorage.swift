// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

/// Read-only storage host implemented by `DeckSQLManager` so list-loaded `ClipboardItem`s
/// share one immutable binding instead of allocating 4-5 closure boxes per item.
protocol ClipboardItemStorageHost: AnyObject, Sendable {
    @concurrent nonisolated func readPreviewData(forItemId id: Int64) async -> Data?
    @MainActor func readPreviewDataSync(forItemId id: Int64, isEncrypted: Bool?) -> Data?
    @MainActor func fetchData(for id: Int64, isEncrypted: Bool?) -> Data?
    @MainActor func fetchRepresentations(for id: Int64) -> Data?
    @concurrent nonisolated func fetchHistoryImageData(
        for id: Int64, uniqueId: String, timestamp: Int64, path: String?, generation: UUID?
    ) async -> Data?
}

/// Row numbers belong to one open history. A restore or a storage change can reuse them.
nonisolated struct HistoryRowID: Hashable, Sendable {
    let id: Int64
    let storageGeneration: UInt64
}

final class ClipboardStorageBinding: @unchecked Sendable {
    weak var host: (any ClipboardItemStorageHost)?
    let dbPath: String?
    let snapshotGeneration: UUID?
    let storageGeneration: UInt64

    nonisolated init(
        host: any ClipboardItemStorageHost,
        dbPath: String?,
        snapshotGeneration: UUID?,
        storageGeneration: UInt64
    ) {
        self.host = host
        self.dbPath = dbPath
        self.snapshotGeneration = snapshotGeneration
        self.storageGeneration = storageGeneration
    }
}

extension ClipboardItem {
    var historyRowID: HistoryRowID? {
        guard let id, id > 0, let storageBinding else { return nil }
        return HistoryRowID(id: id, storageGeneration: storageBinding.storageGeneration)
    }

    /// Main-actor-confined flags packed into 1 byte (8 non-overlapping bits).
    nonisolated struct MainFlags: OptionSet, Sendable {
        let rawValue: UInt8
        static let hasId                         = Self(rawValue: 1 << 0)
        static let isTemporary                   = Self(rawValue: 1 << 1)
        static let receivedFromLAN               = Self(rawValue: 1 << 2)
        static let isMissingFile                 = Self(rawValue: 1 << 3)
        static let hasStoredPreviewData          = Self(rawValue: 1 << 4)
        static let hasDeferredRepresentations    = Self(rawValue: 1 << 5)
        static let hasDeferredFullData           = Self(rawValue: 1 << 6)
        static let hasPlaintextPreviewGeneration = Self(rawValue: 1 << 7)
    }

    /// `dataLock`-confined flags packed into 1 byte.
    nonisolated struct DataFlags: OptionSet, Sendable {
        let rawValue: UInt8
        static let inlineDataIsSearchText = Self(rawValue: 1 << 0)
        static let dataIsFull             = Self(rawValue: 1 << 1)
        static let storedRowEncrypted     = Self(rawValue: 1 << 2)
    }

    /// `analysisLock`-confined flags packed into 1 byte.
    nonisolated struct AnalysisFlags: OptionSet, Sendable {
        let rawValue: UInt8
        static let base64ImageChecked             = Self(rawValue: 1 << 0)
        static let urlChecked                     = Self(rawValue: 1 << 1)
        static let contextAwareCodeLanguageChecked = Self(rawValue: 1 << 2)
        static let calculationResultChecked       = Self(rawValue: 1 << 3)
        static let figmaPayloadChecked            = Self(rawValue: 1 << 4)
    }

    struct DeferredSearchText {
        /// First and last `listTextLength` characters of the full text.
        let head: String
        let tail: String
        let load: () -> String?
        let hasImageOCRText: Bool?
        var isLoaded: Bool
    }

    /// Lazily allocated box holding cold metadata, custom closures, deferred long text,
    /// and transient analysis/thumbnail caches. Stays `nil` on ordinary list-loaded rows
    /// and is released when `evictTransientPayloads()` empties all transient caches.
    final class ColdStorage {
        var customTitle: String?
        var sourceAnchor: SourceAnchor?
        var storedPreviewData: Data?
        var previewDataLoader: (() async -> Data?)?
        var syncPreviewDataLoader: (() -> Data?)?
        var customPlaintextPreviewStorageGeneration: UInt64?
        var deferredSearchText: DeferredSearchText?
        var fullDataLoader: (() -> Data?)?
        var historyImageDataLoader: (() async -> Data?)?
        var inlineRepresentationData: Data?
        var representationDataLoader: (() -> Data?)?

        var cachedThumbnail: NSImage?
        var cachedImageSize: CGSize?
        var cachedHistoryImageDimensions: CGSize?
        var cachedFilePaths: [String]?
        var cachedNormalizedFilePaths: [String]?
        var cachedImageOCRText: ImageOCRText?
        var cachedColorValue: NSColor?
        var cachedBase64Image: NSImage?
        var cachedURL: URL?
        var cachedSmartAnalysis: SmartTextService.DetectionResult?
        var cachedContextAwareCodeLanguage: SmartTextService.CodeLanguage?
        var cachedIsMarkdown: Bool?
        var cachedCalculationResult: SmartTextService.CalculationResult?
        var cachedFigmaPayload: FigmaClipboardPayload?
        var figmaPayloadLastAttempt: TimeInterval = 0
        var cachedPDFThumbnail: NSImage?
        var cachedPDFThumbnailSize: CGSize?

        var isEmpty: Bool {
            customTitle == nil
                && sourceAnchor == nil
                && storedPreviewData == nil
                && previewDataLoader == nil
                && syncPreviewDataLoader == nil
                && customPlaintextPreviewStorageGeneration == nil
                && deferredSearchText == nil
                && fullDataLoader == nil
                && historyImageDataLoader == nil
                && inlineRepresentationData == nil
                && representationDataLoader == nil
                && cachedThumbnail == nil
                && cachedImageSize == nil
                && cachedHistoryImageDimensions == nil
                && cachedFilePaths == nil
                && cachedNormalizedFilePaths == nil
                && cachedImageOCRText == nil
                && cachedColorValue == nil
                && cachedBase64Image == nil
                && cachedURL == nil
                && cachedSmartAnalysis == nil
                && cachedContextAwareCodeLanguage == nil
                && cachedIsMarkdown == nil
                && cachedCalculationResult == nil
                && cachedFigmaPayload == nil
                && figmaPayloadLastAttempt == 0
                && cachedPDFThumbnail == nil
                && cachedPDFThumbnailSize == nil
        }
    }

    // MARK: - Packed Flag & Cold Accessors

    @inline(__always)
    func attachStorageBinding(
        _ binding: ClipboardStorageBinding,
        hasPreview: Bool,
        hasPlaintextPreviewGeneration: Bool,
        hasDeferredRepresentations: Bool,
        hasDeferredFullData: Bool,
        isEncrypted: Bool
    ) {
        storageBinding = binding
        if hasPreview { mainFlags.insert(.hasStoredPreviewData) }
        if hasPlaintextPreviewGeneration { mainFlags.insert(.hasPlaintextPreviewGeneration) }
        if hasDeferredRepresentations { mainFlags.insert(.hasDeferredRepresentations) }
        if hasDeferredFullData { mainFlags.insert(.hasDeferredFullData) }
        dataLock.withLock {
            if isEncrypted {
                dataFlags.insert(.storedRowEncrypted)
            } else {
                dataFlags.remove(.storedRowEncrypted)
            }
        }
    }

    var id: Int64? {
        get {
            access(keyPath: \.id)
            return mainFlags.contains(.hasId) ? rawId : nil
        }
        set {
            withMutation(keyPath: \.id) {
                if let newValue {
                    rawId = newValue
                    mainFlags.insert(.hasId)
                } else {
                    rawId = 0
                    mainFlags.remove(.hasId)
                }
            }
        }
    }

    var tagId: Int {
        get {
            access(keyPath: \.tagId)
            return Int(rawTagId)
        }
        set {
            withMutation(keyPath: \.tagId) {
                rawTagId = Int32(clamping: newValue)
            }
        }
    }

    var isTemporary: Bool {
        get {
            access(keyPath: \.isTemporary)
            return mainFlags.contains(.isTemporary)
        }
        set {
            withMutation(keyPath: \.isTemporary) {
                if newValue { mainFlags.insert(.isTemporary) } else { mainFlags.remove(.isTemporary) }
            }
        }
    }

    var receivedFromLAN: Bool {
        get {
            access(keyPath: \.receivedFromLAN)
            return mainFlags.contains(.receivedFromLAN)
        }
        set {
            withMutation(keyPath: \.receivedFromLAN) {
                if newValue { mainFlags.insert(.receivedFromLAN) } else { mainFlags.remove(.receivedFromLAN) }
            }
        }
    }

    var isMissingFile: Bool {
        get {
            access(keyPath: \.isMissingFile)
            return mainFlags.contains(.isMissingFile)
        }
        set {
            withMutation(keyPath: \.isMissingFile) {
                if newValue { mainFlags.insert(.isMissingFile) } else { mainFlags.remove(.isMissingFile) }
            }
        }
    }

    var hasStoredPreviewData: Bool {
        get { mainFlags.contains(.hasStoredPreviewData) }
        set { if newValue { mainFlags.insert(.hasStoredPreviewData) } else { mainFlags.remove(.hasStoredPreviewData) } }
    }

    var inlineDataIsSearchText: Bool {
        get { dataFlags.contains(.inlineDataIsSearchText) }
        set { if newValue { dataFlags.insert(.inlineDataIsSearchText) } else { dataFlags.remove(.inlineDataIsSearchText) } }
    }

    var dataIsFull: Bool {
        get { dataFlags.contains(.dataIsFull) }
        set { if newValue { dataFlags.insert(.dataIsFull) } else { dataFlags.remove(.dataIsFull) } }
    }

    var storedRowEncrypted: Bool {
        dataFlags.contains(.storedRowEncrypted)
    }

    var base64ImageChecked: Bool {
        get { analysisFlags.contains(.base64ImageChecked) }
        set { if newValue { analysisFlags.insert(.base64ImageChecked) } else { analysisFlags.remove(.base64ImageChecked) } }
    }

    var urlChecked: Bool {
        get { analysisFlags.contains(.urlChecked) }
        set { if newValue { analysisFlags.insert(.urlChecked) } else { analysisFlags.remove(.urlChecked) } }
    }

    var contextAwareCodeLanguageChecked: Bool {
        get { analysisFlags.contains(.contextAwareCodeLanguageChecked) }
        set {
            if newValue { analysisFlags.insert(.contextAwareCodeLanguageChecked) }
            else { analysisFlags.remove(.contextAwareCodeLanguageChecked) }
        }
    }

    var calculationResultChecked: Bool {
        get { analysisFlags.contains(.calculationResultChecked) }
        set {
            if newValue { analysisFlags.insert(.calculationResultChecked) }
            else { analysisFlags.remove(.calculationResultChecked) }
        }
    }

    var figmaPayloadChecked: Bool {
        get { analysisFlags.contains(.figmaPayloadChecked) }
        set {
            if newValue { analysisFlags.insert(.figmaPayloadChecked) }
            else { analysisFlags.remove(.figmaPayloadChecked) }
        }
    }

    var customTitle: String? {
        get {
            access(keyPath: \.customTitle)
            return coldStorageIfPresent()?.customTitle
        }
        set {
            withMutation(keyPath: \.customTitle) {
                if let newValue {
                    ensureColdStorage().customTitle = newValue
                } else {
                    coldStorageIfPresent()?.customTitle = nil
                }
            }
        }
    }

    var sourceAnchor: SourceAnchor? {
        get {
            access(keyPath: \.sourceAnchor)
            return coldStorageIfPresent()?.sourceAnchor
        }
        set {
            withMutation(keyPath: \.sourceAnchor) {
                if let newValue {
                    ensureColdStorage().sourceAnchor = newValue
                } else {
                    coldStorageIfPresent()?.sourceAnchor = nil
                }
            }
        }
    }

    var storedPreviewData: Data? {
        get { coldStorageIfPresent()?.storedPreviewData }
        set {
            if let newValue { ensureColdStorage().storedPreviewData = newValue }
            else { coldStorageIfPresent()?.storedPreviewData = nil }
        }
    }

    var previewDataLoader: (() async -> Data?)? {
        get { coldStorageIfPresent()?.previewDataLoader }
        set {
            if let newValue { ensureColdStorage().previewDataLoader = newValue }
            else { coldStorageIfPresent()?.previewDataLoader = nil }
        }
    }

    var syncPreviewDataLoader: (() -> Data?)? {
        get { coldStorageIfPresent()?.syncPreviewDataLoader }
        set {
            if let newValue { ensureColdStorage().syncPreviewDataLoader = newValue }
            else { coldStorageIfPresent()?.syncPreviewDataLoader = nil }
        }
    }

    var plaintextPreviewStorageGeneration: UInt64? {
        get {
            if let custom = coldStorageIfPresent()?.customPlaintextPreviewStorageGeneration {
                return custom
            }
            return mainFlags.contains(.hasPlaintextPreviewGeneration) ? storageBinding?.storageGeneration : nil
        }
        set {
            if let newValue {
                if let binding = storageBinding, binding.storageGeneration == newValue {
                    mainFlags.insert(.hasPlaintextPreviewGeneration)
                    coldStorageIfPresent()?.customPlaintextPreviewStorageGeneration = nil
                } else {
                    mainFlags.remove(.hasPlaintextPreviewGeneration)
                    ensureColdStorage().customPlaintextPreviewStorageGeneration = newValue
                }
            } else {
                mainFlags.remove(.hasPlaintextPreviewGeneration)
                coldStorageIfPresent()?.customPlaintextPreviewStorageGeneration = nil
            }
        }
    }

    var deferredSearchText: DeferredSearchText? {
        get { coldStorageIfPresent()?.deferredSearchText }
        set {
            if let newValue { ensureColdStorage().deferredSearchText = newValue }
            else { coldStorageIfPresent()?.deferredSearchText = nil }
        }
    }

    var fullDataLoader: (() -> Data?)? {
        get { coldStorageIfPresent()?.fullDataLoader }
        set {
            if let newValue { ensureColdStorage().fullDataLoader = newValue }
            else { coldStorageIfPresent()?.fullDataLoader = nil }
        }
    }

    var historyImageDataLoader: (() async -> Data?)? {
        get { coldStorageIfPresent()?.historyImageDataLoader }
        set {
            if let newValue { ensureColdStorage().historyImageDataLoader = newValue }
            else { coldStorageIfPresent()?.historyImageDataLoader = nil }
        }
    }

    var inlineRepresentationData: Data? {
        get { coldStorageIfPresent()?.inlineRepresentationData }
        set {
            if let newValue { ensureColdStorage().inlineRepresentationData = newValue }
            else { coldStorageIfPresent()?.inlineRepresentationData = nil }
        }
    }

    var representationDataLoader: (() -> Data?)? {
        get { coldStorageIfPresent()?.representationDataLoader }
        set {
            if let newValue { ensureColdStorage().representationDataLoader = newValue }
            else { coldStorageIfPresent()?.representationDataLoader = nil }
        }
    }

    var cachedThumbnail: NSImage? {
        get { coldStorageIfPresent()?.cachedThumbnail }
        set {
            if let newValue { ensureColdStorage().cachedThumbnail = newValue }
            else { coldStorageIfPresent()?.cachedThumbnail = nil }
        }
    }

    var cachedImageSize: CGSize? {
        get { coldStorageIfPresent()?.cachedImageSize }
        set {
            if let newValue { ensureColdStorage().cachedImageSize = newValue }
            else { coldStorageIfPresent()?.cachedImageSize = nil }
        }
    }

    var cachedHistoryImageDimensions: CGSize? {
        get { coldStorageIfPresent()?.cachedHistoryImageDimensions }
        set {
            if let newValue { ensureColdStorage().cachedHistoryImageDimensions = newValue }
            else { coldStorageIfPresent()?.cachedHistoryImageDimensions = nil }
        }
    }

    var cachedFilePaths: [String]? {
        get { coldStorageIfPresent()?.cachedFilePaths }
        set {
            if let newValue { ensureColdStorage().cachedFilePaths = newValue }
            else { coldStorageIfPresent()?.cachedFilePaths = nil }
        }
    }

    var cachedNormalizedFilePaths: [String]? {
        get { coldStorageIfPresent()?.cachedNormalizedFilePaths }
        set {
            if let newValue { ensureColdStorage().cachedNormalizedFilePaths = newValue }
            else { coldStorageIfPresent()?.cachedNormalizedFilePaths = nil }
        }
    }

    var cachedImageOCRText: ImageOCRText? {
        get { coldStorageIfPresent()?.cachedImageOCRText }
        set {
            if let newValue { ensureColdStorage().cachedImageOCRText = newValue }
            else { coldStorageIfPresent()?.cachedImageOCRText = nil }
        }
    }

    var cachedColorValue: NSColor? {
        get { coldStorageIfPresent()?.cachedColorValue }
        set {
            if let newValue { ensureColdStorage().cachedColorValue = newValue }
            else { coldStorageIfPresent()?.cachedColorValue = nil }
        }
    }

    var cachedBase64Image: NSImage? {
        get { coldStorageIfPresent()?.cachedBase64Image }
        set {
            if let newValue { ensureColdStorage().cachedBase64Image = newValue }
            else { coldStorageIfPresent()?.cachedBase64Image = nil }
        }
    }

    var cachedURL: URL? {
        get { coldStorageIfPresent()?.cachedURL }
        set {
            if let newValue { ensureColdStorage().cachedURL = newValue }
            else { coldStorageIfPresent()?.cachedURL = nil }
        }
    }

    var cachedSmartAnalysis: SmartTextService.DetectionResult? {
        get { coldStorageIfPresent()?.cachedSmartAnalysis }
        set {
            if let newValue { ensureColdStorage().cachedSmartAnalysis = newValue }
            else { coldStorageIfPresent()?.cachedSmartAnalysis = nil }
        }
    }

    var cachedContextAwareCodeLanguage: SmartTextService.CodeLanguage? {
        get { coldStorageIfPresent()?.cachedContextAwareCodeLanguage }
        set {
            if let newValue { ensureColdStorage().cachedContextAwareCodeLanguage = newValue }
            else { coldStorageIfPresent()?.cachedContextAwareCodeLanguage = nil }
        }
    }

    var cachedIsMarkdown: Bool? {
        get { coldStorageIfPresent()?.cachedIsMarkdown }
        set {
            if let newValue { ensureColdStorage().cachedIsMarkdown = newValue }
            else { coldStorageIfPresent()?.cachedIsMarkdown = nil }
        }
    }

    var cachedCalculationResult: SmartTextService.CalculationResult? {
        get { coldStorageIfPresent()?.cachedCalculationResult }
        set {
            if let newValue { ensureColdStorage().cachedCalculationResult = newValue }
            else { coldStorageIfPresent()?.cachedCalculationResult = nil }
        }
    }

    var cachedFigmaPayload: FigmaClipboardPayload? {
        get { coldStorageIfPresent()?.cachedFigmaPayload }
        set {
            if let newValue { ensureColdStorage().cachedFigmaPayload = newValue }
            else { coldStorageIfPresent()?.cachedFigmaPayload = nil }
        }
    }

    var figmaPayloadLastAttempt: TimeInterval {
        get { coldStorageIfPresent()?.figmaPayloadLastAttempt ?? 0 }
        set {
            if newValue != 0 { ensureColdStorage().figmaPayloadLastAttempt = newValue }
            else { coldStorageIfPresent()?.figmaPayloadLastAttempt = 0 }
        }
    }

    var cachedPDFThumbnail: NSImage? {
        get { coldStorageIfPresent()?.cachedPDFThumbnail }
        set {
            if let newValue { ensureColdStorage().cachedPDFThumbnail = newValue }
            else { coldStorageIfPresent()?.cachedPDFThumbnail = nil }
        }
    }

    var cachedPDFThumbnailSize: CGSize? {
        get { coldStorageIfPresent()?.cachedPDFThumbnailSize }
        set {
            if let newValue { ensureColdStorage().cachedPDFThumbnailSize = newValue }
            else { coldStorageIfPresent()?.cachedPDFThumbnailSize = nil }
        }
    }
}
