// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// OCR Text Recognition using Vision framework
// Automatically extracts text from images in the background

import AppKit
import Vision

private nonisolated final class OCRCompletionBox: @unchecked Sendable {
    let completion: (String?) -> Void

    init(_ completion: @escaping (String?) -> Void) {
        self.completion = completion
    }
}

private nonisolated struct OCRPendingItem: Sendable {
    enum Source: Sendable {
        case filePaths([String])
        case blob(path: String, databasePath: String, fallback: Data)
        case inline(Data)
        case storedInline(databasePath: String?, databaseGeneration: UUID?, timestamp: Int64, fallback: Data)
    }

    let identity: OCRItemIdentity
    let source: Source
    /// Someone waits for this text, so Low Power Mode does not stop it.
    var isAwaited = false
}

final class OCRService: @unchecked Sendable {
    static let shared = OCRService()

    /// Max image dimension to process (avoids huge images).
    private nonisolated let maxImageDimension: CGFloat = 4096

    /// Reduces OCR workload under Low Power Mode or high thermal state, where OCR causes CPU/energy spikes.
    private nonisolated func currentMaxImageDimension() -> CGFloat {
        let thermal = ProcessInfo.processInfo.thermalState
        if ProcessInfo.processInfo.isLowPowerModeEnabled || thermal == .serious || thermal == .critical {
            return min(maxImageDimension, 2048)
        }
        return maxImageDimension
    }

    private nonisolated let ocrQueue = DispatchQueue(label: "deck.ocr", qos: .utility)

    private nonisolated(unsafe) var processingItems = Set<OCRItemIdentity>()
    private nonisolated(unsafe) var waiters: [OCRItemIdentity: [CheckedContinuation<Void, Never>]] = [:]
    private nonisolated let lock = NSLock()

    // Debounced OCR queue to avoid triggering heavy Vision work for bursts of image copies.
    private nonisolated(unsafe) var pendingItemIds: [Int64] = []
    private nonisolated(unsafe) var pendingItems: [Int64: OCRPendingItem] = [:]
    private nonisolated(unsafe) var drainWorkItem: DispatchWorkItem?
    private nonisolated(unsafe) var isPreparingDeferredImage = false
    private nonisolated(unsafe) var deferredDrainDeadline: DispatchTime?
    private nonisolated let drainDebounce: TimeInterval = 1.5
    private nonisolated let drainInterItemDelay: TimeInterval = 0.8
    private nonisolated let maxPendingItems: Int = 30
    private nonisolated let maxImageDataBytesForOCR: Int = 20 * 1024 * 1024

    private init() {}

    private nonisolated func removeFromProcessing(_ identity: OCRItemIdentity) {
        lock.lock()
        processingItems.remove(identity)
        let finished = waiters.removeValue(forKey: identity) ?? []
        lock.unlock()
        finished.forEach { $0.resume() }
    }

    private nonisolated static func dispatchCompletion(_ completion: OCRCompletionBox, result: String?) {
        DispatchQueue.main.async {
            completion.completion(result)
        }
    }

    private nonisolated static func enqueuePendingItem(
        _ pendingItem: OCRPendingItem,
        itemId: Int64,
        on service: OCRService
    ) {
        service.ocrQueue.async { [weak service] in
            guard let service else { return }

            if service.pendingItems.index(forKey: itemId) == nil {
                service.pendingItems[itemId] = pendingItem
                service.pendingItemIds.append(itemId)

                // Bound memory: keep only the most recent N pending items.
                if service.pendingItemIds.count > service.maxPendingItems {
                    let overflow = service.pendingItemIds.count - service.maxPendingItems
                    for _ in 0..<overflow {
                        let droppedId = service.pendingItemIds.removeFirst()
                        service.pendingItems.removeValue(forKey: droppedId)
                    }
                }
            } else {
                // Refresh stored item snapshot (e.g. filePaths resolved later)
                service.pendingItems[itemId] = pendingItem
            }

            service.scheduleDrain(after: service.drainDebounce)
        }
    }

    // MARK: - Public API

    /// Recognizes text in image data. `completion` receives the text (possibly empty).
    nonisolated func recognizeText(from imageData: Data, completion: @escaping (String?) -> Void) {
        let completion = OCRCompletionBox(completion)
        ocrQueue.async { [weak self] in
            guard let self = self else {
                Self.dispatchCompletion(completion, result: nil)
                return
            }

            guard let cgImage = self.createCGImage(from: imageData) else {
                log.warn("OCR: Failed to create CGImage from data (\(imageData.count) bytes)")
                Self.dispatchCompletion(completion, result: nil)
                return
            }

            self.performOCR(on: cgImage, completion: completion)
        }
    }

    /// Runs OCR on a local image file (downsampled via ImageIO).
    nonisolated func recognizeText(from imageURL: URL, completion: @escaping (String?) -> Void) {
        let completion = OCRCompletionBox(completion)
        ocrQueue.async { [weak self] in
            guard let self = self else {
                Self.dispatchCompletion(completion, result: nil)
                return
            }

            guard let cgImage = self.createCGImage(from: imageURL) else {
                log.warn("OCR: Failed to create CGImage from URL: \(imageURL.path)")
                Self.dispatchCompletion(completion, result: nil)
                return
            }

            self.performOCR(on: cgImage, completion: completion)
        }
    }

    /// Runs OCR on a clipboard item and updates its searchText.
    func processImageItem(_ item: ClipboardItem) {
        guard let pendingItem = makePendingItem(for: item) else { return }
        Self.enqueuePendingItem(pendingItem, itemId: pendingItem.identity.id, on: self)
    }

    /// Runs OCR on a clipboard item right away and returns when its text is saved.
    func recognizeNow(_ item: ClipboardItem, evenInLowPowerMode: Bool = false) async {
        guard var made = makePendingItem(for: item, evenInLowPowerMode: evenInLowPowerMode) else { return }
        made.isAwaited = evenInLowPowerMode
        let pendingItem = made
        await withCheckedContinuation { continuation in
            lock.withLock { waiters[pendingItem.identity, default: []].append(continuation) }
            ocrQueue.async { self.processImageItemImmediate(pendingItem) }
        }
    }

    private func makePendingItem(for item: ClipboardItem, evenInLowPowerMode: Bool = false) -> OCRPendingItem? {
        guard let itemId = item.id, itemId > 0, evenInLowPowerMode || !ProcessInfo.processInfo.isLowPowerModeEnabled else { return nil }
        let isImage = switch item.itemType {
        case .image: true
        default: false
        }
        guard isImage || item.isFileURLImage else { return nil }
        let manager = DeckSQLManager.shared
        let (storageGeneration, databasePath, databaseGeneration) = manager.dbPathLock.withLock {
            (manager.storageGeneration, manager.currentDBPath, manager.snapshotSearchGeneration)
        }
        let identity = OCRItemIdentity(
            id: itemId, uniqueId: item.uniqueId, storageGeneration: storageGeneration,
            isEncrypted: DeckUserDefaults.securityModeEnabled
        )
        let source: OCRPendingItem.Source
        if item.pasteboardType == .fileURL {
            guard let paths = item.filePaths, !paths.isEmpty else { return nil }
            source = .filePaths(paths)
        } else {
            let inline = item.data
            if let blobPath = item.blobPath, !blobPath.isEmpty, let databasePath {
                let fallback = inline.count <= maxImageDataBytesForOCR ? inline : Data()
                source = .blob(path: blobPath, databasePath: databasePath, fallback: fallback)
            } else {
                guard inline.count <= maxImageDataBytesForOCR else { return nil }
                source = item.hasFullData || item.blobPath != nil
                    ? .inline(inline)
                    : .storedInline(databasePath: databasePath, databaseGeneration: databaseGeneration,
                                    timestamp: item.timestamp, fallback: inline)
            }
        }
        return OCRPendingItem(identity: identity, source: source)
    }

    private nonisolated func scheduleDrain(after delay: TimeInterval) {
        let deadline = DispatchTime.now() + delay
        if isPreparingDeferredImage {
            deferredDrainDeadline = deadline
            return
        }
        let nextDeadline = max(deadline, deferredDrainDeadline ?? deadline)
        deferredDrainDeadline = nil
        drainWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.drainPending()
        }
        drainWorkItem = workItem
        ocrQueue.asyncAfter(deadline: nextDeadline, execute: workItem)
    }

    private nonisolated func drainPending() {
        guard !pendingItemIds.isEmpty else { return }

        // If Low Power Mode gets enabled after scheduling, stop draining.
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }

        while !pendingItemIds.isEmpty {
            let itemId = pendingItemIds.removeFirst()
            guard let item = pendingItems.removeValue(forKey: itemId), item.identity.isCurrent else { continue }
            processImageItemImmediate(item)
            break
        }

        if !pendingItemIds.isEmpty {
            scheduleDrain(after: drainInterItemDelay)
        }
    }

    private nonisolated func processImageItemImmediate(_ item: OCRPendingItem) {
        let identity = item.identity
        let itemId = identity.id
        lock.lock()
        let inserted = processingItems.insert(identity).inserted
        lock.unlock()
        guard inserted else { return }

        let filePaths: [String]?
        if case .filePaths(let paths) = item.source { filePaths = paths } else { filePaths = nil }
        let handleResult: (String?) -> Void = { [weak self] recognizedText in
            let trimmed = (recognizedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard identity.isCurrent, !trimmed.isEmpty else {
                self?.removeFromProcessing(identity)
                return
            }

            let maxLength = max(1, DeckUserDefaults.ocrMaxTextLength)
            let finalText = String(trimmed.prefix(maxLength))
            let fileText = filePaths.map(Self.searchTextForFilePaths) ?? ""
            let searchText = fileText.isEmpty ? finalText : fileText + "\n" + finalText
            Task {
                await DeckDataStore.shared.updateItemSearchText(matching: identity, searchText: searchText)
                self?.removeFromProcessing(identity)
            }
        }

        switch item.source {
        case .filePaths(let paths):
            guard let path = paths.first.flatMap(Self.normalizeFilePath),
                  let size = Self.fileSize(at: path), size <= maxImageDataBytesForOCR else {
                removeFromProcessing(identity)
                return
            }
            recognizeText(from: URL(fileURLWithPath: path), completion: handleResult)
        case .blob(let path, let databasePath, let fallback):
            let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            let base = URL(fileURLWithPath: databasePath).deletingLastPathComponent()
                .appendingPathComponent("Blobs", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(base.path + "/"), let size = Self.fileSize(at: url.path) else {
                recognizeCapturedData(fallback, matching: identity, completion: handleResult)
                return
            }
            guard size <= maxImageDataBytesForOCR else {
                removeFromProcessing(identity)
                return
            }
            if !path.hasSuffix(".enc") {
                recognizeText(from: url, completion: handleResult)
            } else {
                recognizeDeferredCapture(matching: identity, fallback: fallback, isAwaited: item.isAwaited, completion: handleResult) {
                    guard let key = await SecurityService.loadSearchKey(), identity.isCurrent,
                          let sealed = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                          sealed.count <= self.maxImageDataBytesForOCR else { return nil }
                    return SecurityService.decryptWithKeySilently(sealed, using: key)
                }
            }
        case .inline(let data):
            recognizeCapturedData(data, matching: identity, completion: handleResult)
        case .storedInline(let databasePath, let databaseGeneration, let timestamp, let fallback):
            recognizeDeferredCapture(matching: identity, fallback: fallback, isAwaited: item.isAwaited, completion: handleResult) {
                await DeckSQLManager.shared.fetchHistoryImageData(
                    for: itemId, uniqueId: identity.uniqueId, timestamp: timestamp,
                    path: databasePath, generation: databaseGeneration
                )
            }
        }
    }

    private nonisolated static func fileSize(at path: String) -> Int? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return (attributes?[.size] as? NSNumber)?.intValue
    }

    private nonisolated func recognizeCapturedData(
        _ data: Data, matching identity: OCRItemIdentity, completion: @escaping (String?) -> Void
    ) {
        guard !data.isEmpty, data.count <= maxImageDataBytesForOCR else {
            removeFromProcessing(identity)
            return
        }
        recognizeText(from: data, completion: completion)
    }

    private nonisolated func recognizeDeferredCapture(
        matching identity: OCRItemIdentity, fallback: Data, isAwaited: Bool, completion: @escaping (String?) -> Void,
        load: @escaping @Sendable () async -> Data?
    ) {
        let completion = OCRCompletionBox(completion)
        isPreparingDeferredImage = true
        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let data = identity.isCurrent ? await load() : nil
            self.ocrQueue.async {
                self.isPreparingDeferredImage = false
                if identity.isCurrent, isAwaited || !ProcessInfo.processInfo.isLowPowerModeEnabled {
                    self.recognizeCapturedData(data ?? fallback, matching: identity, completion: completion.completion)
                } else {
                    self.removeFromProcessing(identity)
                }
                if !self.pendingItemIds.isEmpty { self.scheduleDrain(after: self.drainInterItemDelay) }
            }
        }
    }

    // MARK: - Private Methods
    private nonisolated static func normalizeFilePath(_ path: String) -> String? {
        if path.hasPrefix("file://") {
            if let url = URL(string: path), url.isFileURL {
                return url.path
            }
            let trimmed = String(path.dropFirst("file://".count))
            let decoded = trimmed.removingPercentEncoding ?? trimmed
            return decoded.hasPrefix("/") ? decoded : "/" + decoded
        }
        return path.isEmpty ? nil : path
    }

    private nonisolated static func searchTextForFilePaths(_ paths: [String]) -> String {
        let cleanedPaths = paths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanedPaths.isEmpty else { return "" }

        var tokens: [String] = []
        var seen = Set<String>()

        for rawPath in cleanedPaths {
            if seen.insert(rawPath).inserted {
                tokens.append(rawPath)
            }
            let normalizedPath = normalizeFilePath(rawPath) ?? rawPath
            let fileName = (normalizedPath as NSString).lastPathComponent
            if !fileName.isEmpty, seen.insert(fileName).inserted {
                tokens.append(fileName)
            }
        }

        return tokens.joined(separator: "\n")
    }

    /// Creates a downsampled CGImage (ImageIO) from image data.
    private nonisolated func createCGImage(from imageData: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil) else {
            return nil
        }
        return createDownsampledCGImage(from: source)
    }

    /// Creates a downsampled CGImage (ImageIO) from an image file.
    private nonisolated func createCGImage(from imageURL: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil) else {
            return nil
        }
        return createDownsampledCGImage(from: source)
    }

    private nonisolated func createDownsampledCGImage(from source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(currentMaxImageDimension())
        ]

        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private nonisolated func performOCR(on cgImage: CGImage, completion: OCRCompletionBox) {
        log.debug("OCR: Starting Vision request, image size: \(cgImage.width)x\(cgImage.height)")

        let request = VNRecognizeTextRequest()

        // Configure recognition (degrades automatically based on energy/thermal state).
        let thermal = ProcessInfo.processInfo.thermalState
        let constrained = ProcessInfo.processInfo.isLowPowerModeEnabled || thermal == .serious || thermal == .critical

        let recognitionLevel = DeckUserDefaults.ocrRecognitionLevel.lowercased()
        let userLevel: VNRequestTextRecognitionLevel = (recognitionLevel == "fast") ? .fast : .accurate
        request.recognitionLevel = constrained ? .fast : userLevel
        request.usesLanguageCorrection = constrained ? false : DeckUserDefaults.ocrUsesLanguageCorrection
        let languages = DeckUserDefaults.ocrRecognitionLanguages
        if !languages.isEmpty {
            request.recognitionLanguages = languages
        }

        // Vision reports a failure to the completion handler of a request and also throws it, so there is no handler here:
        // `completion` may only be called once.
        do {
            try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        } catch {
            log.error("OCR Vision error: \(error.localizedDescription)")
            Self.dispatchCompletion(completion, result: nil)
            return
        }

        let observations = request.results ?? []
        log.debug("OCR: Found \(observations.count) text observations")

        let fullText = observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        log.debug("OCR: Recognized text length: \(fullText.count)")
        Self.dispatchCompletion(completion, result: fullText.isEmpty ? nil : fullText)
    }
}
