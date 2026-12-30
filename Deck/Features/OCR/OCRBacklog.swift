// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Recognizes the text in images that were stored without it, such as imported ones, or in all images again. Images
/// are read one at a time, the newest first. It goes on after Deck was quit and waits while Low Power Mode is on.
@MainActor
@Observable
final class OCRBacklog {
    static let shared = OCRBacklog()

    struct Progress: Equatable {
        var done: Int
        var total: Int
    }

    private(set) var isRunning = false
    /// Known as soon as the images are counted.
    private(set) var progress: Progress?

    @ObservationIgnored private var task: Task<Void, Never>?

    private init() {}

    /// Looks at all images, from the newest again if it is already running. Images whose text is known are passed by,
    /// unless they are to be read again.
    func start(readingAgain: Bool) {
        DeckUserDefaults.ocrBacklogReadsAgain = readingAgain
        DeckUserDefaults.ocrBacklogNextID = .max
        run()
    }

    /// Goes on where it was when Deck was quit.
    func resume() {
        guard task == nil, DeckUserDefaults.ocrBacklogNextID > 0 else { return }
        run()
    }

    func stop() {
        DeckUserDefaults.ocrBacklogNextID = 0
        end()
    }

    private func end() {
        task?.cancel()
        task = nil
        isRunning = false
        progress = nil
    }

    private func run() {
        end()
        isRunning = true
        task = Task(priority: .utility) {
            let total = await DeckSQLManager.shared.countImages(below: DeckUserDefaults.ocrBacklogNextID)
            guard !Task.isCancelled else { return }
            progress = Progress(done: 0, total: total)

            while !Task.isCancelled {
                // The images belong to the history as it was when they were read, so they are read again after a wait.
                guard await waitUntilPossible(),
                      let images = await DeckSQLManager.shared.fetchImages(below: DeckUserDefaults.ocrBacklogNextID, limit: 20) else { break }
                guard !Task.isCancelled else { return }
                if images.isEmpty {
                    DeckUserDefaults.ocrBacklogNextID = 0
                    break
                }
                for image in images {
                    guard canRecognize else { break }
                    if DeckUserDefaults.ocrBacklogReadsAgain || !image.hasOCRTextForImage {
                        await OCRService.shared.recognizeNow(image)
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    guard !Task.isCancelled, canRecognize, let id = image.id else { break }
                    DeckUserDefaults.ocrBacklogNextID = id
                    progress?.done += 1
                }
            }
            // After a failed read the position stays, and Deck goes on from it when it is opened again.
            if !Task.isCancelled { end() }
        }
    }

    /// Low Power Mode comes first, and nothing can be saved while the history is being encrypted or decrypted.
    private var canRecognize: Bool {
        !ProcessInfo.processInfo.isLowPowerModeEnabled && !DeckSQLManager.shared.encryptionMigrationInProgress
    }

    private func waitUntilPossible() async -> Bool {
        while !canRecognize, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
        }
        return !Task.isCancelled
    }
}
