// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Scriptable Transformers using JavaScriptCore
// Scripts are loaded from ~/.deck/scripts/

import AppKit
import Foundation

@Observable
nonisolated final class ScriptPluginService: @unchecked Sendable {
    static let shared = ScriptPluginService()

    var plugins: [ScriptPlugin] = []
    let pluginsLock = NSLock()
    var pluginsById: [String: ScriptPlugin] = [:]
    private let permissionLock = NSLock()
    private var grants = Dictionary(uniqueKeysWithValues: ScriptPlugin.Permission.allCases.map {
        ($0, DeckUserDefaults.pluginGrants(for: $0))
    })
    let maxManifestBytes = 64 * 1024
    let maxScriptBytes = 1 * 1024 * 1024
    let reloadQueue = DispatchQueue(label: "deck.script.reload", qos: .utility)
    let reloadLock = NSLock()
    var pendingReloadWorkItem: DispatchWorkItem?
    var lastReloadTime = Date.distantPast
    let minReloadInterval: TimeInterval = 0.3
    let pluginPublishBaseURLString = "https://deckclip.app/plugins/publish"
    let watchQueue = DispatchQueue(label: "deck.script.watch", qos: .utility)
    let watchLock = NSLock()
    var scriptsDirectoryWatcher: FileSystemWatcher?
    var pluginPathWatchers: [String: FileSystemWatcher] = [:]
    // Watch .attrib on directories so new files/folders are noticed.
    let directoryWatchEventMask: DispatchSource.FileSystemEvent = [
        .write, .delete, .rename, .attrib, .extend, .link, .revoke
    ]
    // Do not watch .attrib on files, to avoid a self-triggered reload loop when reading a script.
    let fileWatchEventMask: DispatchSource.FileSystemEvent = [
        .write, .delete, .rename, .extend, .link, .revoke
    ]
    let stateLock = NSLock()
    var executionStates: [String: ExecutionState] = [:]
    let scriptExecutionQueue = DispatchQueue(
        label: "deck.script.execution",
        qos: .utility,
        attributes: .concurrent
    )
    @ObservationIgnored let scriptTimeoutQueue = DispatchQueue(label: "deck.script.timeout", qos: .utility)
    let defaultPluginAuthor = "Deck"
    let legacyDefaultPluginDirectoryNames: Set<String> = [
        "base64-encode",
        "base64-decode",
        "url-encode",
        "url-decode",
        "json-format"
    ]

    enum ExecutionInterruptionReason {
        case timeout
        case cancelled
    }

    final class ExecutionState: @unchecked Sendable {
        private let lock = NSLock()
        private var interruptionReason: ExecutionInterruptionReason?

        func markInterrupted(reason: ExecutionInterruptionReason) {
            lock.lock()
            interruptionReason = reason
            lock.unlock()
        }

        func isInterrupted() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return interruptionReason != nil
        }

        func interruptedByTimeout() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return interruptionReason == .timeout
        }
    }

    final class ScriptCompletionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var isCompleted = false

        @discardableResult
        func complete(_ result: ScriptResult, using completion: @escaping @Sendable (ScriptResult) -> Void) -> Bool {
            lock.lock()
            guard !isCompleted else {
                lock.unlock()
                return false
            }
            isCompleted = true
            lock.unlock()
            completion(result)
            return true
        }
    }

    nonisolated final class FileSystemWatcher {
        private var source: DispatchSourceFileSystemObject?

        init?(
            path: String,
            eventMask: DispatchSource.FileSystemEvent,
            queue: DispatchQueue,
            onChange: @escaping @Sendable (String) -> Void
        ) {
            let fileDescriptor = open(path, O_EVTONLY)
            guard fileDescriptor >= 0 else { return nil }

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fileDescriptor,
                eventMask: eventMask,
                queue: queue
            )
            source.setEventHandler(handler: Self.makeEventHandler(path: path, onChange: onChange))
            source.setCancelHandler(handler: Self.makeCancelHandler(fileDescriptor: fileDescriptor))
            source.resume()
            self.source = source
        }

        private static func makeEventHandler(
            path: String,
            onChange: @escaping @Sendable (String) -> Void
        ) -> @Sendable () -> Void {
            { onChange(path) }
        }

        private static func makeCancelHandler(fileDescriptor: Int32) -> @Sendable () -> Void {
            { close(fileDescriptor) }
        }

        func cancel() {
            source?.cancel()
            source = nil
        }

        deinit {
            cancel()
        }
    }

    var scriptsDirectoryURL: URL {
        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        return homeDir.appendingPathComponent(".deck/scripts", isDirectory: true)
    }

    private init() {
        ensureScriptsDirectory()
        startWatchingScriptsDirectory()
        loadPlugins()
    }

    func authorizedHashes(for permission: ScriptPlugin.Permission) -> [String: String] {
        permissionLock.withLock { grants[permission] ?? [:] }
    }

    /// Bind the grant to the script shown in Settings, even if a reload races the click.
    func setPermission(_ permission: ScriptPlugin.Permission, for plugin: ScriptPlugin, allowed: Bool) {
        guard plugin.permissions.contains(permission) else { return }
        setGrant(permission, pluginId: plugin.id, hash: allowed ? plugin.scriptHash : nil)
    }

    func revokePermissions(for pluginId: String) {
        for permission in ScriptPlugin.Permission.allCases {
            setGrant(permission, pluginId: pluginId, hash: nil)
        }
    }

    private func setGrant(_ permission: ScriptPlugin.Permission, pluginId: String, hash: String?) {
        permissionLock.withLock {
            var hashes = grants[permission] ?? [:]
            guard hashes[pluginId] != hash else { return }
            hashes[pluginId] = hash
            DeckUserDefaults.savePluginGrants(hashes, for: permission)
            grants[permission] = hashes
        }
    }

    /// Lightweight snapshot for high-frequency menus. This avoids making every
    /// clipboard row/card observe `plugins` just to decide whether the submenu
    /// has entries.
    func pluginsSnapshot() -> [ScriptPlugin] {
        pluginsLock.lock()
        defer { pluginsLock.unlock() }
        return plugins
    }

    deinit {
        stopScriptWatchers()
    }

    // MARK: - Plugin Directory

    func openScriptsDirectory() {
        NSWorkspace.shared.open(scriptsDirectoryURL)
    }

    var scriptsPath: String {
        scriptsDirectoryURL.path
    }
}
