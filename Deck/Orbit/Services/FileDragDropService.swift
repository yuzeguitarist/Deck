// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

/// Handles file drag-and-drop: AirDrop sharing and moving to the Trash.
final class FileDragDropService {
    static let shared = FileDragDropService()

    private init() {}

    func shareViaAirDrop(urls: [URL], completion: @escaping (Bool) -> Void) {
        guard !urls.isEmpty else {
            completion(false)
            return
        }

        guard let service = NSSharingService(named: .sendViaAirDrop) else {
            print("FileDragDropService: AirDrop service not available")
            completion(false)
            return
        }

        if service.canPerform(withItems: urls) {
            // Sharing must run on the main thread.
            DispatchQueue.main.async {
                service.perform(withItems: urls)
                print("FileDragDropService: AirDrop initiated for \(urls.count) file(s)")
                completion(true)
            }
        } else {
            print("FileDragDropService: Cannot perform AirDrop with provided items")
            completion(false)
        }
    }

    /// Moves files to the Trash. `completion` reports whether all succeeded, plus any error.
    func moveToTrash(urls: [URL], completion: @escaping (Bool, Error?) -> Void) {
        guard !urls.isEmpty else {
            completion(true, nil)
            return
        }

        let fileManager = FileManager.default
        var allSuccess = true
        var lastError: Error?

        for url in urls {
            do {
                var resultingURL: NSURL?
                try fileManager.trashItem(at: url, resultingItemURL: &resultingURL)
                print("FileDragDropService: Moved to trash: \(url.lastPathComponent)")
            } catch {
                allSuccess = false
                lastError = error
                print("FileDragDropService: Failed to trash \(url.lastPathComponent): \(error)")
            }
        }

        completion(allSuccess, lastError)
    }

}
