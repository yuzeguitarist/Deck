// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import CryptoKit

nonisolated extension ScriptPluginService {
    func readScriptContentFromDisk(for plugin: ScriptPlugin) -> String? {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: plugin.scriptPath)
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            guard size > 0, size <= maxScriptBytes else {
                log.warn("Plugin script too large (\(size) bytes): \(plugin.scriptPath)")
                return nil
            }
        } catch {
            log.warn("Failed to stat plugin script: \(error.localizedDescription)")
            return nil
        }

        guard let scriptContent = try? String(contentsOfFile: plugin.scriptPath, encoding: .utf8) else {
            log.error("Failed to read script: \(plugin.scriptPath)")
            return nil
        }
        return scriptContent
    }

    private func preloadScriptContents(for plugins: [ScriptPlugin]) -> [String: String] {
        var cache: [String: String] = [:]
        cache.reserveCapacity(plugins.count)
        for plugin in plugins {
            guard let content = readScriptContentFromDisk(for: plugin) else { continue }
            cache[plugin.id] = content
        }
        return cache
    }

    // MARK: - Directory Setup

    func ensureScriptsDirectory() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: scriptsDirectoryURL.path) {
            do {
                try fm.createDirectory(at: scriptsDirectoryURL, withIntermediateDirectories: true)
                log.info("Created scripts directory: \(scriptsDirectoryURL.path)")
            } catch {
                log.error("Failed to create scripts directory: \(error)")
                return
            }
        }
        migrateDefaultScripts()
    }

    // MARK: - Plugin Loading

    private func watchEventMask(for path: String) -> DispatchSource.FileSystemEvent {
        var isDirectory = ObjCBool(false)
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return directoryWatchEventMask
        }
        return fileWatchEventMask
    }

    private func makeWatcher(for path: String) -> FileSystemWatcher? {
        FileSystemWatcher(
            path: path,
            eventMask: watchEventMask(for: path),
            queue: watchQueue
        ) { [weak self] changedPath in
            self?.reloadPlugins()
        }
    }

    func startWatchingScriptsDirectory() {
        watchLock.lock()
        defer { watchLock.unlock() }
        guard scriptsDirectoryWatcher == nil else { return }

        let rootPath = scriptsDirectoryURL.standardizedFileURL.path
        scriptsDirectoryWatcher = makeWatcher(for: rootPath)
        if scriptsDirectoryWatcher == nil {
            log.warn("Failed to watch scripts directory: \(rootPath)")
        } else {
            log.info("Started watching scripts directory: \(rootPath)")
        }
    }

    func stopScriptWatchers() {
        watchLock.lock()
        let rootWatcher = scriptsDirectoryWatcher
        let watchers = pluginPathWatchers.values
        scriptsDirectoryWatcher = nil
        pluginPathWatchers.removeAll()
        watchLock.unlock()

        rootWatcher?.cancel()
        for watcher in watchers {
            watcher.cancel()
        }
    }

    private func watchedPaths(for plugins: [ScriptPlugin]) -> Set<String> {
        var paths: Set<String> = []
        paths.formUnion(pluginCandidateDirectoryPaths())
        for plugin in plugins {
            let scriptURL = URL(fileURLWithPath: plugin.scriptPath).standardizedFileURL
            let directoryURL = scriptURL.deletingLastPathComponent().standardizedFileURL
            let manifestURL = directoryURL.appendingPathComponent("manifest.json").standardizedFileURL
            paths.insert(directoryURL.path)
            paths.insert(manifestURL.path)
            paths.insert(scriptURL.path)
        }
        return paths
    }

    private func pluginCandidateDirectoryPaths() -> Set<String> {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: scriptsDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        ) else {
            return []
        }

        var paths: Set<String> = []
        for url in contents {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true,
                  values.isSymbolicLink != true else {
                continue
            }
            paths.insert(url.standardizedFileURL.path)
        }
        return paths
    }

    private func refreshScriptWatchTargets(with plugins: [ScriptPlugin]) {
        let desiredPaths = watchedPaths(for: plugins)

        watchLock.lock()
        defer { watchLock.unlock() }

        if scriptsDirectoryWatcher == nil {
            scriptsDirectoryWatcher = makeWatcher(for: scriptsDirectoryURL.standardizedFileURL.path)
        }

        // Rebuild everything: some editors replace files atomically, leaving the watcher bound to a stale inode.
        for watcher in pluginPathWatchers.values {
            watcher.cancel()
        }
        pluginPathWatchers.removeAll(keepingCapacity: true)

        for path in desiredPaths {
            if let watcher = makeWatcher(for: path) {
                pluginPathWatchers[path] = watcher
            }
        }
    }

    func reloadPlugins() {
        let now = Date()
        reloadLock.lock()
        let elapsed = now.timeIntervalSince(lastReloadTime)
        let delay = elapsed >= minReloadInterval ? 0 : (minReloadInterval - elapsed)
        pendingReloadWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reloadLock.lock()
            self.lastReloadTime = Date()
            self.pendingReloadWorkItem = nil
            self.reloadLock.unlock()
            self.clearExecutionStates()
            self.loadPlugins()
        }
        pendingReloadWorkItem = workItem
        reloadLock.unlock()
        reloadQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    func loadPlugins() {
        var loaded: [ScriptPlugin] = []

        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: scriptsDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        ) else {
            log.warn("Cannot read scripts directory")
            return
        }

        for url in contents {
            guard let resourceValues = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  resourceValues.isDirectory == true else {
                continue
            }

            if resourceValues.isSymbolicLink == true {
                log.warn("Skipping symlinked plugin directory: \(url.path)")
                continue
            }

            if let plugin = loadPlugin(from: url) {
                loaded.append(plugin)
            }
        }

        let loadedById = loaded.reduce(into: [String: ScriptPlugin]()) { result, plugin in
            result[plugin.id] = plugin
        }
        let scriptCache = preloadScriptContents(for: loaded)
        reloadNetworkAuthorizationCache()

        let apply: () -> Void = { [weak self] in
            guard let self else { return }
            self.pluginsLock.lock()
            self.plugins = loaded
            self.pluginsById = loadedById
            self.pluginsLock.unlock()
            self.scriptCacheLock.lock()
            self.scriptContentCache = scriptCache
            self.scriptCacheLock.unlock()
        }
        if Thread.isMainThread {
            apply()
        } else {
            let applyBox = UncheckedSendable(apply)
            DispatchQueue.main.async {
                applyBox.value()
            }
        }

        refreshScriptWatchTargets(with: loaded)
        log.info("Loaded \(loaded.count) script plugins")
    }

    private func loadPlugin(from directory: URL) -> ScriptPlugin? {
        let fm = FileManager.default
        let manifestURL = directory.appendingPathComponent("manifest.json")

        do {
            let attrs = try fm.attributesOfItem(atPath: manifestURL.path)
            if let fileType = attrs[.type] as? FileAttributeType, fileType != .typeRegular {
                log.warn("Invalid manifest type in \(directory.lastPathComponent)")
                return nil
            }
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            if size <= 0 || size > maxManifestBytes {
                log.warn("manifest.json too large (\(size) bytes), skipping plugin: \(directory.lastPathComponent)")
                return nil
            }
        } catch {
            log.warn("Invalid or missing manifest.json in \(directory.lastPathComponent)")
            return nil
        }

        guard let manifestData = try? Data(contentsOf: manifestURL, options: [.mappedIfSafe]),
              let manifest = try? JSONDecoder().decode(ScriptManifest.self, from: manifestData) else {
            log.warn("Invalid or missing manifest.json in \(directory.lastPathComponent)")
            return nil
        }

        let scriptURL = directory.appendingPathComponent(manifest.main)
        guard isURL(scriptURL, within: directory) else {
            log.warn("Script path escapes plugin directory, skipping plugin: \(directory.lastPathComponent)")
            return nil
        }
        let scriptPath = scriptURL.path

        guard fm.fileExists(atPath: scriptPath) else {
            log.warn("Script file not found: \(scriptPath)")
            return nil
        }

        do {
            let attrs = try fm.attributesOfItem(atPath: scriptPath)
            if let fileType = attrs[.type] as? FileAttributeType, fileType != .typeRegular {
                log.warn("Invalid script file type, skipping plugin: \(directory.lastPathComponent)")
                return nil
            }
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            if size <= 0 || size > maxScriptBytes {
                log.warn("Script file too large (\(size) bytes), skipping plugin: \(directory.lastPathComponent)")
                return nil
            }
        } catch {
            log.warn("Failed to read script file attributes, skipping plugin: \(directory.lastPathComponent)")
            return nil
        }

        let requiresNetwork = manifest.permissions?.network ?? false
        let scriptHash = requiresNetwork ? computeScriptHash(at: scriptPath) : nil

        return ScriptPlugin(
            id: directory.lastPathComponent,
            name: manifest.name,
            description: manifest.description,
            author: manifest.author,
            version: manifest.version,
            scriptPath: scriptPath,
            scriptHash: scriptHash,
            icon: manifest.icon,
            requiresNetwork: requiresNetwork
        )
    }

    private func computeScriptHash(at path: String) -> String? {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            if size <= 0 || size > maxScriptBytes {
                log.warn("Script file too large for hashing (\(size) bytes): \(path)")
                return nil
            }
            let data = try Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe])
            let hash = SHA256.hash(data: data)
            return hash.compactMap { String(format: "%02x", $0) }.joined()
        } catch {
            log.warn("Failed to hash script file: \(error.localizedDescription)")
            return nil
        }
    }

    func plugin(by pluginId: String) -> ScriptPlugin? {
        pluginsLock.lock()
        defer { pluginsLock.unlock() }
        return pluginsById[pluginId]
    }

    func pluginDisplayName(for pluginId: String) -> String? {
        plugin(by: pluginId)?.name
    }
}
