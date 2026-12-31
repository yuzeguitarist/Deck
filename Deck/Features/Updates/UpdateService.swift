// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Minimal GitHub-Releases DMG updater (no Sparkle)
// - Check GitHub Releases -> pick highest SemVer (robust tag parsing)
// - Download Deck.dmg
// - Mount DMG (hdiutil -plist) -> copy .app (ditto)
// - Verify signature TeamID matches current app (Security.framework)
// - Generate a temp shell script to self-replace atomically
// - Remove quarantine xattr recursively before relaunch
// Requires: macOS 13+ (async/await). Works best on macOS 14+ (Observation).

import AppKit
import Foundation
import os

@Observable
@MainActor
final class UpdateService {
    static let shared = UpdateService()
    private(set) static weak var existing: UpdateService?

    private(set) var isChecking: Bool = false
    private(set) var isInstalling: Bool = false
    private(set) var downloadProgress: Double? = nil
    var isBusy: Bool { isChecking || isInstalling || downloadProgress != nil }
    private(set) var availableUpdate: UpdateInfo? = nil
    private(set) var statusText: String? = nil
    private(set) var lastError: String? = nil
    private(set) var lastCheckedAt: Date? = nil

    var includePrereleases: Bool = false
    var autoCheckInterval: TimeInterval = 12 * 60 * 60 // 12h throttling

    private let owner = "yuzeguitarist"
    private let repo = "Deck"
    /// GitHub is asked when the proxy does not answer. It allows each address few requests, so it comes second.
    private let updateBaseURLs = [
        URL(string: "https://deck-update-proxy.deckclip.app")!,
        GitHubAPI.baseURL
    ]
    private let lastUpdateCheckKey = "deck.lastUpdateCheckAt"
    private let noUpdateCooldownKey = "deck.updateNoUpdateCooldownUntil"
    private let noUpdateCooldownInterval: TimeInterval = 60 * 60
    private let pendingUpdateVersionKey = "deck.pendingUpdateVersion"
    private let didShowCongratsVersionKey = "deck.didShowUpdateCongratsVersion"
    private let lastArtifactCleanupVersionKey = "deck.lastUpdateArtifactCleanupVersion"

    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Deck", category: "UpdateService")

    private init() {
        Self.existing = self
    }

    func autoCheckIfNeeded() {
        let now = Date()
        if let last = UserDefaults.standard.object(forKey: lastUpdateCheckKey) as? Date,
           now.timeIntervalSince(last) < autoCheckInterval {
            return
        }
        checkForUpdates(trigger: .background)
    }

    func checkForUpdates(userInitiated: Bool = true) {
        let trigger: UpdateCheckTrigger = userInitiated ? .settings : .background
        checkForUpdates(trigger: trigger)
    }

    func checkForUpdates(trigger: UpdateCheckTrigger) {
        Task { _ = await _checkForUpdates(trigger: trigger) }
    }

    @discardableResult
    func checkForUpdates(trigger: UpdateCheckTrigger) async -> UpdateInfo? {
        await _checkForUpdates(trigger: trigger)
    }

    func installAvailableUpdate() {
        guard let update = availableUpdate else { return }
        install(update)
    }

    func install(_ update: UpdateInfo) {
        Task { await _install(update) }
    }

    func restoreAvailableUpdateFromPersistedRecord() {
        guard availableUpdate == nil else { return }
        do {
            let local = try UpdaterCore.localAppVersion()
            guard let record = try UpdateHashRecordStore.loadValidatedRecord() else { return }
            guard let persisted = record.toUpdateInfo() else { return }
            guard persisted.version > local else { return }
            availableUpdate = persisted
        } catch {
            // Ignore local record errors; online update checks still work.
            logger.error("恢复本地更新记录失败：\((error as NSError).localizedDescription, privacy: .public)")
        }
    }

    /// Runs startup update artifact and `/Applications` backup cleanup only when a pending update
    /// finished installing or when the running app version changed since the last cleanup, avoiding
    /// filesystem scans on every launch and ProcessRenewal.
    func shouldRunStartupArtifactCleanup() -> Bool {
        let defaults = UserDefaults.standard
        if let pending = defaults.string(forKey: pendingUpdateVersionKey), !pending.isEmpty {
            return true
        }
        let current = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !current.isEmpty else { return false }
        return defaults.string(forKey: lastArtifactCleanupVersionKey) != current
    }

    func markStartupArtifactCleanupCompleted() {
        let current = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !current.isEmpty else { return }
        UserDefaults.standard.set(current, forKey: lastArtifactCleanupVersionKey)
    }

    @discardableResult
    func cleanupUpdateArtifactsForCurrentVersion() -> Bool {
        UpdaterCore.cleanupUpdateArtifactsForCurrentVersion()
    }

    @discardableResult
    func cleanupOldAppBackupsInApplications() -> Int {
        UpdaterCore.cleanupOldAppBackupsInApplications()
    }

    func shouldShowPostUpdateCongrats(didRemoveCurrentUpdate: Bool) -> Bool {
        guard didRemoveCurrentUpdate else { return false }
        guard let pending = UserDefaults.standard.string(forKey: pendingUpdateVersionKey), !pending.isEmpty else {
            return false
        }

        let raw = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty else { return false }

        let current = UpdaterCore.normalizedVersionPrefix(from: raw) ?? raw
        guard pending == current else { return false }

        let shown = UserDefaults.standard.string(forKey: didShowCongratsVersionKey)
        guard shown != pending else { return false }

        UserDefaults.standard.set(pending, forKey: didShowCongratsVersionKey)
        UserDefaults.standard.removeObject(forKey: pendingUpdateVersionKey)
        return true
    }

    private func markPendingUpdate(version: String) {
        UserDefaults.standard.set(version, forKey: pendingUpdateVersionKey)
    }

    // MARK: - Internal

    private func _setStatus(_ text: String?) {
        statusText = text
        if let text { logger.info("\(text, privacy: .public)") }
    }

    private func _fail(_ error: Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        lastError = message
        logger.error("\(message, privacy: .public)")
    }

    private func _clearError() {
        lastError = nil
    }

    private func requestUpdatePromptRefresh(_ update: UpdateInfo) {
        NotificationCenter.default.post(name: .deckRefreshUpdatePrompt, object: update)
    }

    private func _checkForUpdates(trigger: UpdateCheckTrigger) async -> UpdateInfo? {
        guard !isChecking else { return availableUpdate }
        let now = Date()
        if !trigger.ignoresCooldown, isNoUpdateCooldownActive(now: now) {
            return availableUpdate
        }

        _clearError()
        let check = Diagnostics.begin(.updateCheck)
        isChecking = true
        defer { isChecking = false }

        _setStatus(NSLocalizedString("正在检查更新…", comment: "Checking for updates"))

        do {
            let local = try UpdaterCore.localAppVersion()
            let latest = try await UpdaterCore.fetchLatestUpdateInfoWithFallback(
                owner: owner,
                repo: repo,
                includePrereleases: includePrereleases,
                expectedDMGName: "Deck.dmg",
                apiBaseURLs: updateBaseURLs
            )

            lastCheckedAt = Date()
            UserDefaults.standard.set(lastCheckedAt, forKey: lastUpdateCheckKey)

            if latest.version > local {
                try UpdateHashRecordStore.persist(update: latest)
                availableUpdate = latest
                clearNoUpdateCooldown()
                _setStatus(
                    String(
                        format: NSLocalizedString("有可用更新：%@", comment: "Found new version"),
                        latest.versionString
                    )
                )
            } else {
                availableUpdate = nil
                if !trigger.ignoresCooldown {
                    setNoUpdateCooldown(from: now)
                }
                _setStatus(
                    trigger.userInitiated
                        ? String(
                            format: NSLocalizedString("已是最新版本（%@）", comment: "Already latest version"),
                            "\(local)"
                        )
                        : nil
                )
            }
            check?.finish()
        } catch {
            check?.finish(Task.isCancelled ? .cancelled : .failed)
            _fail(error)
            _setStatus(nil)
        }

        return availableUpdate
    }

    private func isNoUpdateCooldownActive(now: Date) -> Bool {
        guard let until = UserDefaults.standard.object(forKey: noUpdateCooldownKey) as? Date else {
            return false
        }
        return now < until
    }

    private func setNoUpdateCooldown(from date: Date) {
        let until = date.addingTimeInterval(noUpdateCooldownInterval)
        UserDefaults.standard.set(until, forKey: noUpdateCooldownKey)
    }

    private func clearNoUpdateCooldown() {
        UserDefaults.standard.removeObject(forKey: noUpdateCooldownKey)
    }

    private func _install(_ update: UpdateInfo) async {
        guard !isInstalling else { return }
        _clearError()

        // Prevent updating when running from App Translocation (common if user runs from DMG/Downloads).
        if UpdaterCore.isAppTranslocated(Bundle.main.bundleURL) {
            _fail(UpdateError.translocatedApp)
            return
        }

        isInstalling = true
        downloadProgress = 0
        defer {
            // In normal flow, app quits -> this won't matter; still keep sane.
            isInstalling = false
            downloadProgress = nil
        }

        _setStatus(NSLocalizedString("正在进行更新安全校验…", comment: "Update preflight security check"))

        let verifiedUpdate: UpdateInfo
        do {
            verifiedUpdate = try await performInstallPreflight(for: update)
        } catch {
            _fail(error)
            _setStatus(nil)
            return
        }

        let assetName = verifiedUpdate.assetName
        _setStatus(
            String(
                format: NSLocalizedString("正在下载 %@…", comment: "Downloading update"),
                assetName
            )
        )

        let progressHandler: @Sendable (Double) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self else { return }
                let clamped = max(0, min(1, progress))
                self.downloadProgress = clamped
                let percent = Int((clamped * 100).rounded())
                self._setStatus(
                    String(
                        format: NSLocalizedString("正在下载 %@… %@%%", comment: "Downloading update with percent"),
                        assetName,
                        "\(percent)"
                    )
                )
            }
        }

        do {
            let plan = try await downloadAndPrepareInstallPlanWithRecovery(
                for: verifiedUpdate,
                progress: progressHandler
            )

            switch plan {
            case .manualDMG(_, let dmgURL):
                NSWorkspace.shared.activateFileViewerSelecting([dmgURL])
                NSWorkspace.shared.open(dmgURL)
                _fail(UpdateError.installDirectoryNotWritable(dmgPath: dmgURL.path))
                _setStatus(nil)
                return

            case .automatic(let workDir, let scriptURL, let arguments):
                await MainActor.run {
                    self._setStatus(NSLocalizedString("正在安装并重启…", comment: "Installing and restarting"))
                }

                // Launch installer script (background), then mark pending only once started.
                try UpdaterCore.launchInstallScript(
                    scriptURL: scriptURL,
                    arguments: arguments
                )

                let marker = workDir.appendingPathComponent("started", isDirectory: false)
                let didStart = await UpdaterCore.waitForFile(at: marker, timeout: 8.0)
                if !didStart {
                    _fail(UpdateError.installScriptDidNotStart)
                    _setStatus(nil)
                    return
                }

                markPendingUpdate(version: verifiedUpdate.versionString)

                // Give the script a tiny head-start to spawn, then quit.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    NSApplication.shared.terminate(nil)
                }
            }
        } catch {
            _fail(error)
            _setStatus(nil)
        }
    }

    private func downloadAndPrepareInstallPlanWithRecovery(
        for update: UpdateInfo,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> UpdaterCore.InstallPlan {
        do {
            return try await prepareInstallPlan(
                for: update,
                downloadURLOverride: nil,
                progress: progress
            )
        } catch let error as UpdateError {
            switch error {
            case .downloadedFileSizeMismatch, .downloadedFileHashMismatch:
                return try await recoverFromDownloadedIntegrityMismatch(
                    for: update,
                    progress: progress
                )
            default:
                throw error
            }
        } catch {
            throw error
        }
    }

    private func prepareInstallPlan(
        for update: UpdateInfo,
        downloadURLOverride: URL?,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> UpdaterCore.InstallPlan {
        try await Task.detached(priority: .userInitiated) {
            try await UpdaterCore.downloadAndPrepareInstallPlan(
                for: update,
                downloadURLOverride: downloadURLOverride,
                progress: progress
            )
        }.value
    }

    private func recoverFromDownloadedIntegrityMismatch(
        for update: UpdateInfo,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> UpdaterCore.InstallPlan {
        _setStatus(NSLocalizedString("检测到更新资源可能刚被替换，正在重新校验…", comment: "Update install recovery: revalidating after mismatch"))

        let runningVersion = try UpdaterCore.localAppVersion()
        let updateVersion = normalizedVersionToken(update.versionString)
        if let latestHash = await fetchLatestReleaseHashForRecovery() {
            let latestVersion = normalizedVersionToken(latestHash.version)
            if latestVersion != updateVersion {
                let latest = try await latestUpdateInfo(synchronizedWith: latestHash, runningVersion: runningVersion)
                try UpdateHashRecordStore.persist(update: latest)
                availableUpdate = latest
                _setStatus(NSLocalizedString("检测到新版本，请重新确认后再更新。", comment: "Update version changed, reconfirm"))
                requestUpdatePromptRefresh(latest)
                throw UpdateError.updateVersionChangedRequiresConfirmation(newTag: latest.tag)
            }

            if !matchesIntegrity(update, latestHash: latestHash) {
                let latest = try await latestUpdateInfo(synchronizedWith: latestHash, runningVersion: runningVersion)
                try UpdateHashRecordStore.persist(update: latest)
                availableUpdate = latest
                _setStatus(NSLocalizedString("检测到更新资源已刷新，请再次确认后更新。", comment: "Update asset changed, reconfirm"))
                requestUpdatePromptRefresh(latest)
                throw UpdateError.updateAssetChangedRequiresConfirmation(newTag: latest.tag)
            }
        }

        _setStatus(NSLocalizedString("检测到下载节点仍在同步最新安装包，正在重试下载…", comment: "Update install recovery: retry download"))
        try? await Task.sleep(nanoseconds: 1_200_000_000)

        do {
            return try await prepareInstallPlan(
                for: update,
                downloadURLOverride: UpdaterCore.cacheBustedURL(from: update.downloadURL),
                progress: progress
            )
        } catch let error as UpdateError {
            switch error {
            case .downloadedFileSizeMismatch, .downloadedFileHashMismatch:
                if let latestHash = await fetchLatestReleaseHashForRecovery() {
                    let latestVersion = normalizedVersionToken(latestHash.version)
                    if latestVersion != updateVersion {
                        let latest = try await latestUpdateInfo(synchronizedWith: latestHash, runningVersion: runningVersion)
                        try UpdateHashRecordStore.persist(update: latest)
                        availableUpdate = latest
                        _setStatus(NSLocalizedString("检测到新版本，请重新确认后再更新。", comment: "Update version changed, reconfirm"))
                        requestUpdatePromptRefresh(latest)
                        throw UpdateError.updateVersionChangedRequiresConfirmation(newTag: latest.tag)
                    }

                    if !matchesIntegrity(update, latestHash: latestHash) {
                        let latest = try await latestUpdateInfo(synchronizedWith: latestHash, runningVersion: runningVersion)
                        try UpdateHashRecordStore.persist(update: latest)
                        availableUpdate = latest
                        _setStatus(NSLocalizedString("检测到更新资源已刷新，请再次确认后更新。", comment: "Update asset changed, reconfirm"))
                        requestUpdatePromptRefresh(latest)
                        throw UpdateError.updateAssetChangedRequiresConfirmation(newTag: latest.tag)
                    }
                }

                throw UpdateError.downloadedAssetStillPropagating(tag: update.tag)
            default:
                throw error
            }
        } catch {
            throw error
        }
    }

    private func fetchLatestReleaseHashForRecovery() async -> UpdaterCore.ReleaseHashInfo? {
        do {
            return try await UpdaterCore.fetchLatestReleaseHashWithFallback(
                owner: owner,
                repo: repo,
                expectedDMGName: "Deck.dmg",
                apiBaseURLs: updateBaseURLs
            )
        } catch {
            logger.error("重新拉取更新摘要失败：\((error as NSError).localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func latestUpdateInfo(
        synchronizedWith latestHash: UpdaterCore.ReleaseHashInfo,
        runningVersion: SemVer
    ) async throws -> UpdateInfo {
        let latestVersion = normalizedVersionToken(latestHash.version)
        if let parsedRemote = SemVer.extract(from: latestHash.version), parsedRemote <= runningVersion {
            availableUpdate = nil
            UpdateHashRecordStore.clearRecord()
            throw UpdateError.updateDowngradeBlocked(current: runningVersion.description, candidate: parsedRemote.description)
        }

        let latest = try await UpdaterCore.fetchLatestUpdateInfoWithFallback(
            owner: owner,
            repo: repo,
            includePrereleases: includePrereleases,
            expectedDMGName: "Deck.dmg",
            apiBaseURLs: updateBaseURLs
        )

        guard latest.version > runningVersion else {
            availableUpdate = nil
            UpdateHashRecordStore.clearRecord()
            throw UpdateError.updateDowngradeBlocked(current: runningVersion.description, candidate: latest.versionString)
        }

        let detailVersion = normalizedVersionToken(latest.versionString)
        guard detailVersion == latestVersion else {
            throw UpdateError.updateHashInfoInconsistent(latestVersion: latestVersion, detailVersion: detailVersion)
        }

        return latest.withIntegrity(
            assetSHA256: latestHash.sha256,
            assetSize: latestHash.size ?? latest.assetSize,
            assetVersionTag: latestHash.version,
            assetName: latestHash.assetName
        )
    }

    private func matchesIntegrity(_ update: UpdateInfo, latestHash: UpdaterCore.ReleaseHashInfo) -> Bool {
        guard update.assetSHA256.caseInsensitiveCompare(latestHash.sha256) == .orderedSame else {
            return false
        }

        if let expectedSize = update.assetSize, let latestSize = latestHash.size, expectedSize != latestSize {
            return false
        }

        if latestHash.assetName.caseInsensitiveCompare(update.assetName) != .orderedSame {
            return false
        }

        let localAssetVersion = normalizedVersionToken(update.assetVersionTag)
        let remoteAssetVersion = normalizedVersionToken(latestHash.version)
        return localAssetVersion == remoteAssetVersion
    }

    private func performInstallPreflight(for update: UpdateInfo) async throws -> UpdateInfo {
        let runningVersion = try UpdaterCore.localAppVersion()
        guard update.version > runningVersion else {
            availableUpdate = nil
            UpdateHashRecordStore.clearRecord()
            throw UpdateError.updateDowngradeBlocked(current: runningVersion.description, candidate: update.versionString)
        }

        guard let localRecord = try UpdateHashRecordStore.loadValidatedRecord() else {
            throw UpdateError.updateHashRecordMissing
        }

        let localVersion = normalizedVersionToken(localRecord.version)
        let updateVersion = normalizedVersionToken(update.versionString)

        guard localVersion == updateVersion else {
            throw UpdateError.updateRecordVersionMismatch(expected: localVersion, got: updateVersion)
        }

        let latestHash = try await UpdaterCore.fetchLatestReleaseHashWithFallback(
            owner: owner,
            repo: repo,
            expectedDMGName: "Deck.dmg",
            apiBaseURLs: updateBaseURLs
        )

        let latestVersion = normalizedVersionToken(latestHash.version)
        if latestVersion != localVersion {
            let latest = try await latestUpdateInfo(synchronizedWith: latestHash, runningVersion: runningVersion)
            try UpdateHashRecordStore.persist(update: latest)
            availableUpdate = latest
            _setStatus(NSLocalizedString("检测到新版本，请重新确认后再更新。", comment: "Update version changed, reconfirm"))
            requestUpdatePromptRefresh(latest)
            throw UpdateError.updateVersionChangedRequiresConfirmation(newTag: latest.tag)
        }

        guard latestHash.sha256.caseInsensitiveCompare(localRecord.sha256) == .orderedSame else {
            throw UpdateError.updateHashMismatch(local: localRecord.sha256, remote: latestHash.sha256)
        }

        if let localSize = localRecord.size, let remoteSize = latestHash.size, localSize != remoteSize {
            throw UpdateError.updateAssetSizeMismatch(local: localSize, remote: remoteSize)
        }

        let expectedAssetName = localRecord.assetName
        if latestHash.assetName.caseInsensitiveCompare(expectedAssetName) != .orderedSame {
            throw UpdateError.updateAssetNameMismatch(expected: expectedAssetName, got: latestHash.assetName)
        }

        // Upgrade legacy 1.4.7 cached UpdateHashRecord entries that lacked `signatureDownloadURL`
        // by refreshing release metadata for the same verified version/hash before downloading.
        // Review in 1.5.0. Remove after the oldest supported cache format stores the signature URL.
        if update.signatureDownloadURL == nil {
            let refreshed = try await latestUpdateInfo(synchronizedWith: latestHash, runningVersion: runningVersion)
            try UpdateHashRecordStore.persist(update: refreshed)
            availableUpdate = refreshed
            return refreshed
        }

        return update.withIntegrity(
            assetSHA256: latestHash.sha256,
            assetSize: latestHash.size ?? localRecord.size ?? update.assetSize,
            assetVersionTag: latestHash.version,
            assetName: latestHash.assetName
        )
    }

    private func normalizedVersionToken(_ raw: String) -> String {
        if let parsed = SemVer.extract(from: raw) {
            return parsed.description
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
