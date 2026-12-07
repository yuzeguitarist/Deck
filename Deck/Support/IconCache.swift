// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import os.lock

nonisolated final class IconCache: @unchecked Sendable {
    static let shared = IconCache()

    /// Base icons keyed by file path.
    private let baseCache: NSCache<NSString, NSImage>

    /// Sized copies keyed by file path + size.
    private let sizedCache: NSCache<NSString, NSImage>
    private let loadingQueue = DispatchQueue(label: "com.deck.file-icons", qos: .utility)

    private init() {
        let base = NSCache<NSString, NSImage>()
        base.countLimit = 400

        let sized = NSCache<NSString, NSImage>()
        sized.countLimit = 800

        self.baseCache = base
        self.sizedCache = sized
    }

    /// Returns the cached icon for a file path.
    /// - Important: Do not mutate the returned image (e.g. `.size`). Use `icon(forFile:size:)` instead.
    func icon(forFile path: String) -> NSImage {
        baseIcon(forFile: path)
    }

    func cachedIcon(forFile path: String) -> NSImage? {
        baseCache.object(forKey: path as NSString)
    }

    func loadIcon(forFile path: String) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = cachedIcon(forFile: path) { return cached }

        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let icon: NSImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                loadingQueue.async {
                    guard !cancelled.withLock({ $0 }) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    // The serial lane rechecks the shared cache before asking AppKit.
                    let icon = autoreleasepool { self.baseIcon(forFile: path) }
                    continuation.resume(returning: icon)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        return Task.isCancelled ? nil : icon
    }

    func icon(forFile path: String, size: NSSize) -> NSImage {
        let w = Int(size.width.rounded())
        let h = Int(size.height.rounded())
        let key = "\(path)|\(w)x\(h)" as NSString

        if let cached = sizedCache.object(forKey: key) {
            return cached
        }

        let base = baseIcon(forFile: path)
        guard let sized = base.copy() as? NSImage else {
            return base
        }
        sized.size = NSSize(width: CGFloat(w), height: CGFloat(h))
        sizedCache.setObject(sized, forKey: key)
        return sized
    }

    private func baseIcon(forFile path: String) -> NSImage {
        let key = path as NSString
        if let cached = baseCache.object(forKey: key) {
            return cached
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        baseCache.setObject(icon, forKey: key)
        return icon
    }
}
