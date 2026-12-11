// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import os.lock

@Observable
final class ClipboardItem: Identifiable, Equatable {
    struct PasteboardSnapshot: Sendable {
        struct Item: Sendable {
            let types: [String]
            let dataByType: [String: Data]
            let stringByType: [String: String]

            nonisolated var pasteboardTypes: [PasteboardType] {
                types.map { PasteboardType(rawValue: $0) }
            }

            nonisolated func data(forType type: PasteboardType) -> Data? {
                dataByType[type.rawValue]
            }

            nonisolated func string(forType type: PasteboardType) -> String? {
                stringByType[type.rawValue]
            }
        }

        let items: [Item]
        let fileURLPaths: [String]
        let fallbackImageData: Data?
        let timestamp: Int64
        let appPath: String
        let appName: String
        let changeCount: Int

        nonisolated var firstItem: Item? {
            items.first
        }
    }

    struct ParsedPayload: Sendable {
        let pasteboardTypeRaw: String
        let data: Data
        let previewData: Data?
        let timestamp: Int64
        let appPath: String
        let appName: String
        let searchText: String
        let contentLength: Int
        let itemType: ClipItemType
    }

    var id: Int64?
    let uniqueId: String
    let pasteboardType: PasteboardType
    @ObservationIgnored
    var inlineData: Data
    /// When true, `inlineData` is empty and the payload bytes are `searchText` UTF-8.
    /// This avoids keeping a second copy of plain-text clipboard bytes.
    @ObservationIgnored
    var inlineDataIsSearchText = false
    /// In-memory preview bytes for freshly captured or full-loaded items.
    /// List-mode rows keep this `nil` and hydrate on demand via `loadPreviewData()`
    /// so paginated history holds zero image BLOBs off-screen.
    @ObservationIgnored
    private var storedPreviewData: Data?
    @ObservationIgnored
    var hasStoredPreviewData: Bool
    @ObservationIgnored
    var previewDataLoader: (() async -> Data?)?
    @ObservationIgnored
    var syncPreviewDataLoader: (() -> Data?)?

    var previewData: Data? {
        dataLock.withLock { storedPreviewData }
    }

    @ObservationIgnored
    var plaintextPreviewStorageGeneration: UInt64?
    let blobPath: String?
    private(set) var timestamp: Int64
    let appPath: String
    let appName: String
    var customTitle: String?
    var sourceAnchor: SourceAnchor?
    /// List rows keep only the head of a long text in memory; `searchText` reads the
    /// rest from the database on first access, so every caller still sees the full
    /// text. `listText` never loads and is what list rendering uses.
    @ObservationIgnored
    private var storedSearchText: String
    @ObservationIgnored
    private var deferredSearchText: DeferredSearchText?
    /// Zero-ObjC wrapper around a stable-address `os_unfair_lock` slot.
    nonisolated struct UnfairLockSlot: @unchecked Sendable {
        private let pointer: UnsafeMutablePointer<os_unfair_lock>
        init(_ pointer: UnsafeMutablePointer<os_unfair_lock>) { self.pointer = pointer }
        @inline(__always) func lock() { os_unfair_lock_lock(pointer) }
        @inline(__always) func unlock() { os_unfair_lock_unlock(pointer) }
        @inline(__always) func withLock<T>(_ body: () throws -> T) rethrows -> T {
            os_unfair_lock_lock(pointer)
            defer { os_unfair_lock_unlock(pointer) }
            return try body()
        }
    }

    /// Three contiguous `os_unfair_lock` slots (`[0]=searchText`, `[1]=data`, `[2]=analysis`)
    /// in a single 16-byte allocation instead of three ObjC `NSLock` + `pthread_mutex_t` objects.
    private nonisolated struct LockTriple: @unchecked Sendable {
        let base: UnsafeMutablePointer<os_unfair_lock>
        init() {
            let ptr = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 3)
            ptr.initialize(repeating: os_unfair_lock(), count: 3)
            self.base = ptr
        }
        func slot(_ offset: Int) -> UnfairLockSlot { UnfairLockSlot(base + offset) }
        func deallocate() { base.deallocate() }
    }

    @ObservationIgnored
    private nonisolated let lockTriple = LockTriple()

    deinit {
        lockTriple.deallocate()
    }

    private nonisolated var searchTextLock: UnfairLockSlot { lockTriple.slot(0) }

    private struct DeferredSearchText {
        /// First and last `listTextLength` characters of the full text.
        let head: String
        let tail: String
        let load: () -> String?
        let hasImageOCRText: Bool?
        var isLoaded: Bool
    }

    /// The text that analysis samples are cut from, without loading a deferred text.
    var analysisTextSource: AnalysisTextSource {
        if let deferred = searchTextLock.withLock({ deferredSearchText }) {
            return .headAndTail(head: deferred.head, tail: deferred.tail)
        }
        return .full(searchText)
    }

    /// False when a deferred long text could not be read back. Writing or pasting such
    /// an item would store or paste only its head.
    var isSearchTextComplete: Bool {
        completeSearchText != nil
    }

    var completeSearchText: String? {
        access(keyPath: \.searchText)
        _ = resolvedSearchText()
        return searchTextLock.withLock { deferredSearchText?.isLoaded == false ? nil : storedSearchText }
    }

    /// Texts longer than this many UTF-8 bytes are deferred in list rows.
    nonisolated static let deferredSearchTextThreshold = 65_536
    /// Characters kept in memory for a deferred text; list rendering never needs more.
    nonisolated static let listTextLength = 32_768

    var searchText: String {
        get {
            access(keyPath: \.searchText)
            return resolvedSearchText()
        }
        set {
            let oldValue = resolvedSearchText()
            withMutation(keyPath: \.searchText) {
                searchTextLock.withLock {
                    storedSearchText = newValue
                    deferredSearchText = nil
                }
            }
            searchTextDidChange(from: oldValue)
        }
    }

    /// The text for rendering list rows: the full text, or at least its first
    /// `listTextLength` characters. Never reads the database.
    var listText: String {
        access(keyPath: \.searchText)
        return searchTextLock.withLock { storedSearchText }
    }

    var hasOCRTextForImage: Bool {
        guard itemType == .image || isFileURLImage else { return false }
        access(keyPath: \.searchText)
        searchTextLock.lock()
        if let available = deferredSearchText?.hasImageOCRText {
            searchTextLock.unlock()
            return available
        }
        let text = storedSearchText
        searchTextLock.unlock()
        // Legacy file images may still be waiting for their paths to be loaded.
        if pasteboardType == .fileURL { return ocrTextForImage != nil }
        return Self.hasNonWhitespace(text)
    }

    private func resolvedSearchText() -> String {
        // The database read runs outside the lock so it can never wait on a queue
        // that is itself waiting for this item.
        let pendingLoad: (() -> String?)? = searchTextLock.withLock {
            guard let deferred = deferredSearchText, !deferred.isLoaded else { return nil }
            return deferred.load
        }
        guard let pendingLoad else { return searchTextLock.withLock { storedSearchText } }
        let full = pendingLoad()
        return searchTextLock.withLock {
            if let full, var deferred = deferredSearchText, !deferred.isLoaded {
                deferred.isLoaded = true
                deferredSearchText = deferred
                storedSearchText = full
            }
            return storedSearchText
        }
    }

    /// Keeps only the head of a long text that is already stored in the database.
    /// Call right after creating an item from a database row.
    func deferLongSearchText(loader: @escaping () -> String?) {
        guard let input = deferredTextInput(), let sample = Self.prepareDeferredText(input) else { return }
        installDeferredText(sample, loader: loader)
    }

    nonisolated struct DeferredTextInput: Sendable {
        let text: String
        let resolveURL: Bool
        var imageOCRFilePrefix: String? = nil
    }

    nonisolated struct DeferredTextSample: Sendable {
        let head: String
        let tail: String
        let url: URL?
        let hasImageOCRText: Bool?
    }

    func deferredTextInput() -> DeferredTextInput? {
        guard !inlineDataIsSearchText else { return nil }
        let text = searchTextLock.withLock { storedSearchText }
        guard text.utf8.count > Self.deferredSearchTextThreshold else { return nil }
        let resolveURL = (pasteboardType == .string || itemType == .url) && analysisLock.withLock { !urlChecked }
        let imageOCRFilePrefix: String?
        if pasteboardType == .fileURL {
            imageOCRFilePrefix = (itemType == .image || isFileURLImage) ? self.imageOCRFilePrefix : nil
        } else {
            imageOCRFilePrefix = itemType == .image ? "" : nil
        }
        return DeferredTextInput(text: text, resolveURL: resolveURL, imageOCRFilePrefix: imageOCRFilePrefix)
    }

    nonisolated static func prepareDeferredText(_ input: DeferredTextInput) -> DeferredTextSample? {
        let text = input.text
        // More than 2 * listTextLength characters: every sample of up to that many
        // characters is then exactly "first half + marker + last half", which the head
        // and tail reproduce (see AnalysisTextSource).
        guard let headEnd = text.index(text.startIndex, offsetBy: listTextLength, limitedBy: text.endIndex),
              let tailStart = text.index(text.endIndex, offsetBy: -listTextLength, limitedBy: headEnd),
              tailStart != headEnd else { return nil }
        // Resolve facts that depend on the full text while it is in hand.
        return DeferredTextSample(head: String(text[..<headEnd]), tail: String(text[tailStart...]),
                                  url: input.resolveURL ? text.asCompleteURL() : nil,
                                  hasImageOCRText: input.imageOCRFilePrefix.map { filePrefix in
                                      filePrefix.isEmpty ? hasNonWhitespace(text) : imageOCRText(from: text, stripping: filePrefix) != nil
                                  })
    }

    func installDeferredText(_ sample: DeferredTextSample, loader: @escaping () -> String?) {
        analysisLock.withLock {
            if !urlChecked {
                cachedURL = sample.url
                urlChecked = true
            }
        }
        searchTextLock.withLock {
            storedSearchText = sample.head
            deferredSearchText = DeferredSearchText(head: sample.head, tail: sample.tail, load: loader,
                                                    hasImageOCRText: sample.hasImageOCRText, isLoaded: false)
        }
    }

    /// Returns a loaded long text to its head; the next `searchText` read reloads it.
    func releaseLoadedSearchText() {
        searchTextLock.withLock {
            // When the payload bytes are the text itself, keep it: dropping it would
            // make the payload depend on a database read.
            guard !inlineDataIsSearchText, var deferred = deferredSearchText, deferred.isLoaded else { return }
            deferred.isLoaded = false
            deferredSearchText = deferred
            storedSearchText = deferred.head
        }
    }

    private func searchTextDidChange(from oldValue: String) {
        let searchText = resolvedSearchText()
        do {
            cachedImageOCRText = nil
            if inlineDataIsSearchText, !searchText.utf8.elementsEqual(oldValue.utf8) {
                inlineData = Data(oldValue.utf8)
                inlineDataIsSearchText = false
            }
            guard searchText != oldValue else { return }
            searchTextVersion &+= 1
            base64ImageChecked = false
            cachedBase64Image = nil
            urlChecked = false
            cachedURL = nil
            analysisLock.lock()
            cachedSmartAnalysis = nil
            cachedContextAwareCodeLanguage = nil
            contextAwareCodeLanguageChecked = false
            cachedIsMarkdown = nil
            cachedCalculationResult = nil
            calculationResultChecked = false
            analysisLock.unlock()
        }
    }
    private(set) var searchTextVersion: UInt64 = 0
    let contentLength: Int
    var tagId: Int
    var isTemporary: Bool
    /// Items received over LAN sharing (Multipeer / direct connect) on this Mac and written to history.
    var receivedFromLAN: Bool
    var isMissingFile: Bool = false

    @ObservationIgnored
    var dataIsFull: Bool

    @ObservationIgnored
    var fullDataLoader: (() -> Data?)?

    @ObservationIgnored
    var historyImageDataLoader: (() async -> Data?)?

    @ObservationIgnored
    let inlineRepresentationData: Data?

    @ObservationIgnored
    var representationDataLoader: (() -> Data?)?

    nonisolated var dataLock: UnfairLockSlot { lockTriple.slot(1) }

    nonisolated var analysisLock: UnfairLockSlot { lockTriple.slot(2) }
    
    @ObservationIgnored
    private(set) var itemType: ClipItemType = .text
    
    @ObservationIgnored
    var cachedThumbnail: NSImage?
    
    @ObservationIgnored
    var cachedImageSize: CGSize?

    @ObservationIgnored
    private(set) var cachedHistoryImageDimensions: CGSize?
    
    @ObservationIgnored
    var cachedFilePaths: [String]?

    @ObservationIgnored
    var cachedNormalizedFilePaths: [String]?

    @ObservationIgnored
    var cachedImageOCRText: ImageOCRText?

    struct ImageOCRText {
        let value: String?
    }
    
    @ObservationIgnored
    var cachedColorValue: NSColor?

    @ObservationIgnored
    var cachedBase64Image: NSImage?

    @ObservationIgnored
    var base64ImageChecked: Bool = false

    @ObservationIgnored
    var urlChecked: Bool = false

    @ObservationIgnored
    var cachedURL: URL?
    
    @ObservationIgnored
    var analysisSample: String {
        analysisTextSource.sample(maxLength: Const.maxSmartAnalysisLength)
    }

    nonisolated static func sampleText(_ text: String, maxLength: Int) -> String {
        guard maxLength > 0 else { return "" }

        guard let cut = text.index(text.startIndex, offsetBy: maxLength, limitedBy: text.endIndex),
              cut != text.endIndex else {
            return text
        }
        let headLen = maxLength / 2
        let tailLen = maxLength - headLen
        return String(text.prefix(headLen)) + "\n…\n" + String(text.suffix(tailLen))
    }
    
    @ObservationIgnored
    var cachedSmartAnalysis: SmartTextService.DetectionResult?

    @ObservationIgnored
    var cachedContextAwareCodeLanguage: SmartTextService.CodeLanguage?

    @ObservationIgnored
    var contextAwareCodeLanguageChecked: Bool = false
    
    @ObservationIgnored
    var cachedIsMarkdown: Bool?

    @ObservationIgnored
    var cachedCalculationResult: SmartTextService.CalculationResult?

    @ObservationIgnored
    var calculationResultChecked: Bool = false

    @ObservationIgnored
    var figmaPayloadChecked: Bool = false

    @ObservationIgnored
    var cachedFigmaPayload: FigmaClipboardPayload?

    @ObservationIgnored
    var figmaPayloadLastAttempt: TimeInterval = 0

    init(
        pasteboardType: PasteboardType,
        data: Data,
        previewData: Data?,
        hasStoredPreviewData: Bool? = nil,
        timestamp: Int64,
        appPath: String,
        appName: String,
        customTitle: String? = nil,
        sourceAnchor: SourceAnchor? = nil,
        searchText: String,
        contentLength: Int,
        tagId: Int = -1,
        isTemporary: Bool = false,
        receivedFromLAN: Bool = false,
        id: Int64? = nil,
        uniqueId: String? = nil,
        blobPath: String? = nil,
        dataIsFull: Bool = true,
        dataLoader: (() -> Data?)? = nil,
        itemType: ClipItemType? = nil,
        representationData: Data? = nil
    ) {
        self.pasteboardType = pasteboardType
        self.inlineData = Data()
        self.storedPreviewData = previewData
        self.hasStoredPreviewData = hasStoredPreviewData ?? (previewData?.isEmpty == false)
        self.inlineRepresentationData = representationData
        self.uniqueId = uniqueId ?? ClipboardRepresentations.uniqueID(primaryData: data, archive: representationData)
        self.timestamp = timestamp
        self.appPath = appPath
        self.appName = appName
        self.customTitle = Self.normalizedCustomTitle(customTitle)
        self.sourceAnchor = sourceAnchor
        self.storedSearchText = searchText
        self.contentLength = contentLength
        self.tagId = tagId
        self.isTemporary = isTemporary
        self.receivedFromLAN = receivedFromLAN
        self.id = id
        self.blobPath = blobPath
        self.dataIsFull = dataIsFull
        self.fullDataLoader = dataLoader
        self.adoptPayloadData(data)

        if pasteboardType == .fileURL, let urlString = String(data: data, encoding: .utf8) {
            cachedFilePaths = Self.splitNewlineSeparated(urlString).filter { !$0.isEmpty }
        }

        self.itemType = itemType ?? detectItemType()
    }

    convenience init(parsedPayload payload: ParsedPayload, sourceAnchor: SourceAnchor? = nil, representationData: Data? = nil) {
        self.init(
            pasteboardType: PasteboardType(rawValue: payload.pasteboardTypeRaw),
            data: payload.data,
            previewData: payload.previewData,
            timestamp: payload.timestamp,
            appPath: payload.appPath,
            appName: payload.appName,
            sourceAnchor: sourceAnchor,
            searchText: payload.searchText,
            contentLength: payload.contentLength,
            tagId: -1,
            itemType: payload.itemType,
            representationData: representationData
        )
    }

    convenience init?(with pasteboard: NSPasteboard, pasteboardItem: NSPasteboardItem? = nil) {
        guard let item = pasteboardItem ?? pasteboard.pasteboardItems?.first else { return nil }
        
        let app = NSWorkspace.shared.frontmostApplication
        let filteredTypes = Self.filteredPasteboardTypes(from: item.types)

        guard let type = PasteboardType.supportedTypes.first(where: { filteredTypes.contains($0) }) else {
            let rawTypes = item.types.map(\.rawValue).joined(separator: ",")
            switch Self.resolveTextFallbackPayload(from: item, filteredTypes: filteredTypes) {
            case .payload(let payload):
                log.debug("Creating item with text fallback [\(payload.mode)] types: [\(rawTypes)]")
                self.init(
                    pasteboardType: payload.pasteboardType,
                    data: payload.data,
                    previewData: payload.previewData,
                    timestamp: Int64(Date().timeIntervalSince1970),
                    appPath: app?.bundleURL?.path ?? "",
                    appName: app?.localizedName ?? "",
                    searchText: payload.searchText,
                    contentLength: payload.contentLength,
                    tagId: -1
                )
                return
            case .figmaMarker:
                log.debug("Text fallback aborted for Figma marker types: [\(rawTypes)]")
                return nil
            case .none:
                break
            }

            if let imageData = Self.imageDataFromPasteboard(pasteboard) {
                let previewData = Self.generatePreviewThumbnailData(from: imageData)
                self.init(
                    pasteboardType: .png,
                    data: imageData,
                    previewData: previewData,
                    timestamp: Int64(Date().timeIntervalSince1970),
                    appPath: app?.bundleURL?.path ?? "",
                    appName: app?.localizedName ?? "",
                    searchText: "",
                    contentLength: imageData.count,
                    tagId: -1
                )
                return
            }
            return nil
        }

        var resolvedType = type
        log.debug("Creating item with type: \(type.rawValue)")

        let plainTextCandidate = item.string(forType: .string)
        let hasPlainTextCandidate = (type == .rtf || type == .rtfd || type == .flatRTFD)
            && plainTextCandidate.map { !Self.normalizedPlainText($0).isEmpty } == true

        var content: Data?
        var filePaths: [String] = []
        if type == .publicURL {
            // Some apps (Safari, Notes, Music, Podcasts...) may write `public.url`.
            // Normalize it into plain string so downstream URL detection works consistently.
            let urlString = item.string(forType: .publicURL)
                ?? Self.decodeStringFromData(item.data(forType: .publicURL))
                ?? plainTextCandidate

            guard let urlString, !urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            resolvedType = .string
            content = urlString.data(using: .utf8) ?? Data()
        } else if (type == .rtfd || type == .flatRTFD),
           hasPlainTextCandidate,
           let plainData = plainTextCandidate?.data(using: .utf8) {
            // Prefer plain text for RTFD to avoid heavy decoding and NSSecureCoding warnings.
            resolvedType = .string
            content = plainData
        } else if type.isFile() {
            filePaths = Self.filePaths(from: pasteboard, item: item)

            guard !filePaths.isEmpty else { return nil }

            log.debug("Captured file URLs (count=\(filePaths.count))")
            let filePathsString = filePaths.joined(separator: "\n")
            content = filePathsString.data(using: .utf8) ?? Data()
        } else {
            content = item.data(forType: type)
            if content == nil, type.isImage(), let imageData = Self.imageDataFromPasteboard(pasteboard) {
                resolvedType = .png
                content = imageData
            }
            // Tools such as PixPin put only uncompressed TIFF on the pasteboard; one screenshot can be tens of MB (#176).
            if let raw = content, resolvedType == .tiff || resolvedType == .bmp,
               let png = Self.pngDataIfSmaller(fromRaster: raw) {
                resolvedType = .png
                content = png
            }
        }
        
        guard let content = content else { return nil }
        
        var previewData: Data?
        var attributedString = NSAttributedString()
        
        if resolvedType.isText() {
            if (resolvedType == .rtf || resolvedType == .rtfd || resolvedType == .flatRTFD),
               hasPlainTextCandidate {
                // Avoid decoding RTF/RTFD when plain text is already available to sidestep Obj-C decode warnings.
                attributedString = NSAttributedString(string: plainTextCandidate ?? "")
            } else {
                attributedString = NSAttributedString(with: content, type: resolvedType) ?? NSAttributedString()
            }
            let trimmedText = Self.normalizedPlainText(attributedString.string)

            if trimmedText.isEmpty,
               (resolvedType == .rtf || resolvedType == .rtfd),
               let imageData = Self.imageDataFromAttributedString(attributedString) {
                let previewData = Self.generatePreviewThumbnailData(from: imageData)
                self.init(
                    pasteboardType: .png,
                    data: imageData,
                    previewData: previewData,
                    timestamp: Int64(Date().timeIntervalSince1970),
                    appPath: app?.bundleURL?.path ?? "",
                    appName: app?.localizedName ?? "",
                    searchText: "",
                    contentLength: imageData.count,
                    tagId: -1
                )
                return
            }

            guard !trimmedText.isEmpty else { return nil }
            
            if resolvedType == .rtf || resolvedType == .rtfd || resolvedType == .flatRTFD {
                // Avoid re-serializing rich text during parsing; keep original content as source of truth.
                previewData = nil
            } else {
                let previewAttr = attributedString.length > 250
                    ? attributedString.attributedSubstring(from: NSMakeRange(0, 250))
                    : attributedString
                previewData = previewAttr.toData(with: resolvedType)
            }
        }
        
        // Text uses character length; images/files use data byte size
        let length = resolvedType.isText() ? attributedString.length : content.count

        let searchText: String
        if resolvedType.isText() {
            searchText = attributedString.string
        } else if resolvedType.isFile() {
            searchText = Self.searchTextForFilePaths(filePaths)
        } else {
            searchText = ""
        }

        self.init(
            pasteboardType: resolvedType,
            data: content,
            previewData: previewData,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: app?.bundleURL?.path ?? "",
            appName: app?.localizedName ?? "",
            searchText: searchText,
            contentLength: length,
            tagId: -1
        )
    }

    convenience init?(snapshot: PasteboardSnapshot) {
        guard let payload = Self.parseSnapshotPayload(snapshot) else { return nil }
        self.init(parsedPayload: payload)
    }

    @ObservationIgnored
    var cachedPDFThumbnail: NSImage?
    @ObservationIgnored
    var cachedPDFThumbnailSize: CGSize?

    func updateTag(_ newTagId: Int) {
        tagId = newTagId
    }
    
    func updateTimestamp() {
        timestamp = Int64(Date().timeIntervalSince1970)
    }

    func updateTimestamp(to newTimestamp: Int64) {
        timestamp = newTimestamp
    }

    func loadHistoryImageThumbnail(fitting pixelBounds: CGSize, prefersOriginal: Bool = false) async -> HistoryImageThumbnail? {
        guard !Task.isCancelled else { return nil }
        // A large original was decoded for this size before.
        let storedBlobPath = prefersOriginal || pasteboardType == .fileURL ? nil : blobPath
        if let storedBlobPath, let stored = await HistoryThumbnailStore.load(blobPath: storedBlobPath, fitting: pixelBounds) {
            guard !Task.isCancelled else { return nil }
            cachedHistoryImageDimensions = stored.sourceSize
            return HistoryImageThumbnail(image: stored.image, sourceSize: stored.sourceSize, satisfiesRequest: true, isPreferredSavedPreview: false)
        }
        let isFile = pasteboardType == .fileURL
        let filePath = isFile ? await historyImageFilePath() : nil
        let needsDeferredOriginal = !isFile && blobPath == nil && !hasFullData
        let savedPreview: Data?
        if let existing = previewData, !existing.isEmpty {
            savedPreview = existing
        } else if !isFile, hasStoredPreviewData {
            savedPreview = await loadPreviewData()
        } else {
            savedPreview = (!isFile && !hasFullData && !inlineData.isEmpty) ? data : nil
        }
        guard !Task.isCancelled else { return nil }
        let original: Data?
        if needsDeferredOriginal {
            if !prefersOriginal, let savedPreview, !savedPreview.isEmpty,
               let thumbnail = await Self.decodeSavedHistoryImageThumbnail(
                   savedPreview, fitting: pixelBounds, requiresFullSize: true
               ) {
                return Task.isCancelled ? nil : thumbnail
            }
            guard !Task.isCancelled else { return nil }
            original = await historyImageData()
        } else {
            original = !isFile && hasFullData ? data : nil
        }
        let input = HistoryImageThumbnailInput(
            fileURLImagePath: filePath,
            blobPath: blobPath,
            previewData: savedPreview,
            originalData: original
        )
        let thumbnail = await Self.decodeHistoryImageThumbnail(
            input, fitting: pixelBounds, prefersOriginal: prefersOriginal || needsDeferredOriginal
        )
        guard !Task.isCancelled else { return nil }
        if let sourceSize = thumbnail?.sourceSize {
            cachedHistoryImageDimensions = sourceSize
            if let storedBlobPath, let image = thumbnail?.image {
                HistoryThumbnailStore.save(image, sourceSize: sourceSize, blobPath: storedBlobPath, fitting: pixelBounds)
            }
        }
        return thumbnail
    }

    /// Dimensions describe the source image, independently of the stored preview size.
    func loadHistoryImageDimensions() async -> CGSize? {
        if let cachedHistoryImageDimensions { return cachedHistoryImageDimensions }
        guard !Task.isCancelled else { return nil }

        let size: CGSize?
        if pasteboardType == .fileURL, let path = await historyImageFilePath() {
            size = await Self.readHistoryImageDimensions(filePath: path)
        } else if pasteboardType.isImage() {
            if let blobPath {
                size = await Self.readHistoryImageDimensions(blobPath: blobPath)
            } else if let original = await historyImageData() {
                size = await Self.readHistoryImageDimensions(data: original)
            } else {
                return nil
            }
        } else {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        cachedHistoryImageDimensions = size
        return size
    }

    /// Fetches `preview_data` on demand without pinning the compressed BLOB on this item.
    func loadPreviewData() async -> Data? {
        if let existing = dataLock.withLock({ storedPreviewData }), !existing.isEmpty {
            return existing
        }
        guard hasStoredPreviewData, let loader = previewDataLoader else { return nil }
        return await loader()
    }

    /// Synchronous preview resolution for non-async persistence/transfer paths.
    func resolvedPreviewData() -> Data? {
        if let existing = dataLock.withLock({ storedPreviewData }), !existing.isEmpty {
            return existing
        }
        guard hasStoredPreviewData, let loader = syncPreviewDataLoader else { return nil }
        return loader()
    }

    /// Evicts transient off-window binary payloads and decoded thumbnails while preserving
    /// identity, metadata, and exact re-hydration via deferred DB/blob loaders.
    func evictTransientPayloads() {
        dataLock.withLock {
            if previewDataLoader != nil || syncPreviewDataLoader != nil {
                storedPreviewData = nil
            }
            if !inlineData.isEmpty {
                if blobPath != nil || (!dataIsFull && fullDataLoader != nil) {
                    inlineData = Data()
                    inlineDataIsSearchText = false
                } else if itemType == .image, pasteboardType != .fileURL, fullDataLoader != nil {
                    inlineData = Data()
                    inlineDataIsSearchText = false
                    dataIsFull = false
                }
            }
        }
        analysisLock.withLock {
            cachedThumbnail = nil
            cachedBase64Image = nil
            base64ImageChecked = false
        }
        cachedPDFThumbnail = nil
        cachedPDFThumbnailSize = nil
        releaseLoadedSearchText()
    }

    static func == (lhs: ClipboardItem, rhs: ClipboardItem) -> Bool {
        lhs.uniqueId == rhs.uniqueId && lhs.id == rhs.id
    }
}

/// Text that samples for content analysis are cut from. A deferred long text keeps
/// its first and last `ClipboardItem.listTextLength` characters, enough to rebuild any
/// sample of up to `2 * listTextLength` characters exactly as from the full text.
nonisolated enum AnalysisTextSource: Sendable {
    case full(String)
    case headAndTail(head: String, tail: String)

    /// Same result as `ClipboardItem.sampleText(fullText, maxLength:)`.
    func sample(maxLength: Int) -> String {
        switch self {
        case .full(let text):
            return ClipboardItem.sampleText(text, maxLength: maxLength)
        case .headAndTail(let head, let tail):
            guard maxLength > 0 else { return "" }
            assert(maxLength <= head.count + tail.count, "sample longer than the kept head and tail")
            let headLength = maxLength / 2
            return String(head.prefix(headLength)) + "\n…\n" + String(tail.suffix(maxLength - headLength))
        }
    }

    func prefix(_ length: Int) -> String {
        switch self {
        case .full(let text): return String(text.prefix(length))
        case .headAndTail(let head, _): return String(head.prefix(length))
        }
    }
}

