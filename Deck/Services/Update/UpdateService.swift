// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Minimal GitHub-Releases DMG updater (no Sparkle)
// - Check GitHub Releases -> pick highest SemVer (robust tag parsing)
// - Download Deck.dmg
// - Mount DMG (hdiutil -plist) -> copy .app (ditto)
// - Verify signature TeamID matches current app (Security.framework)
// - Generate a temp shell script to self-replace atomically
// - Remove quarantine xattr recursively before relaunch
// Requires: macOS 13+ (async/await). Works best on macOS 14+ (Observation).

import AppKit
import CryptoKit
import Foundation
import Observation
import Security
import os

// MARK: - Public Model

struct UpdateInfo: Identifiable, Sendable {
    let id = UUID()
    let version: SemVer
    let tag: String
    let releasePageURL: URL
    let downloadURL: URL
    let releaseNotes: String?
    let publishedAt: Date?
    let assetName: String
    let assetSHA256: String
    let assetSize: Int64?
    let assetVersionTag: String

    var versionString: String { version.description }

    func withIntegrity(
        assetSHA256: String,
        assetSize: Int64?,
        assetVersionTag: String,
        assetName: String
    ) -> UpdateInfo {
        UpdateInfo(
            version: version,
            tag: tag,
            releasePageURL: releasePageURL,
            downloadURL: downloadURL,
            releaseNotes: releaseNotes,
            publishedAt: publishedAt,
            assetName: assetName,
            assetSHA256: assetSHA256,
            assetSize: assetSize,
            assetVersionTag: assetVersionTag
        )
    }
}

enum UpdateCheckTrigger {
    case settings
    case daily
    case background

    var ignoresCooldown: Bool { self == .daily || self == .settings }
    var userInitiated: Bool { self == .settings }
}

// MARK: - Update Service

@Observable
@MainActor
final class UpdateService {
    static let shared = UpdateService()

    private(set) var isChecking: Bool = false
    private(set) var isInstalling: Bool = false
    private(set) var downloadProgress: Double? = nil
    private(set) var availableUpdate: UpdateInfo? = nil
    private(set) var statusText: String? = nil
    private(set) var lastError: String? = nil
    private(set) var lastCheckedAt: Date? = nil

    var includePrereleases: Bool = false
    var autoCheckInterval: TimeInterval = 12 * 60 * 60 // 12h throttling
    // Product policy: updates only verify SHA-256 + Bundle ID; signature / Team ID is not enforced.
    var enforceCodeSignature: Bool = false

    private let owner = "yuzeguitarist"
    private let repo = "Deck"
    private let updateProxyBaseURLs = [
        URL(string: "https://deck-update-proxy.deckclip.app")!
    ]
    private let lastUpdateCheckKey = "deck.lastUpdateCheckAt"
    private let noUpdateCooldownKey = "deck.updateNoUpdateCooldownUntil"
    private let noUpdateCooldownInterval: TimeInterval = 60 * 60
    private let pendingUpdateVersionKey = "deck.pendingUpdateVersion"
    private let didShowCongratsVersionKey = "deck.didShowUpdateCongratsVersion"

    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Deck", category: "UpdateService")

    private init() {}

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
                apiBaseURLs: updateProxyBaseURLs
            )

            lastCheckedAt = Date()
            UserDefaults.standard.set(lastCheckedAt, forKey: lastUpdateCheckKey)

            if latest.version > local {
                try UpdateHashRecordStore.persist(update: latest)
                availableUpdate = latest
                clearNoUpdateCooldown()
                _setStatus(
                    String(
                        format: NSLocalizedString("发现新版本：%@", comment: "Found new version"),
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
        } catch {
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
            let enforceCodeSign = false
            let plan = try await downloadAndPrepareInstallPlanWithRecovery(
                for: verifiedUpdate,
                progress: progressHandler,
                enforceCodeSign: enforceCodeSign
            )

            await MainActor.run {
                self._setStatus(NSLocalizedString("正在安装并重启…", comment: "Installing and restarting"))
            }

            markPendingUpdate(version: verifiedUpdate.versionString)

            // Launch installer script (background), then quit current app.
            try UpdaterCore.launchInstallScript(
                scriptURL: plan.scriptURL,
                arguments: plan.arguments,
                requiresAdmin: plan.requiresAdmin
            )

            let marker = plan.workDir.appendingPathComponent("started", isDirectory: false)
            let didStart = await UpdaterCore.waitForFile(at: marker, timeout: 8.0)
            if !didStart {
                _fail(UpdateError.installScriptDidNotStart)
                _setStatus(nil)
                return
            }

            // Give the script a tiny head-start to spawn, then quit.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                NSApplication.shared.terminate(nil)
            }
        } catch {
            _fail(error)
            _setStatus(nil)
        }
    }

    private func downloadAndPrepareInstallPlanWithRecovery(
        for update: UpdateInfo,
        progress: (@Sendable (Double) -> Void)? = nil,
        enforceCodeSign: Bool
    ) async throws -> UpdaterCore.InstallPlan {
        do {
            return try await prepareInstallPlan(
                for: update,
                downloadURLOverride: nil,
                progress: progress,
                enforceCodeSign: enforceCodeSign
            )
        } catch let error as UpdateError {
            switch error {
            case .downloadedFileSizeMismatch, .downloadedFileHashMismatch:
                return try await recoverFromDownloadedIntegrityMismatch(
                    for: update,
                    progress: progress,
                    enforceCodeSign: enforceCodeSign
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
        progress: (@Sendable (Double) -> Void)? = nil,
        enforceCodeSign: Bool
    ) async throws -> UpdaterCore.InstallPlan {
        try await Task.detached(priority: .userInitiated) {
            try await UpdaterCore.downloadAndPrepareInstallPlan(
                for: update,
                downloadURLOverride: downloadURLOverride,
                progress: progress,
                enforceCodeSign: enforceCodeSign
            )
        }.value
    }

    private func recoverFromDownloadedIntegrityMismatch(
        for update: UpdateInfo,
        progress: (@Sendable (Double) -> Void)? = nil,
        enforceCodeSign: Bool
    ) async throws -> UpdaterCore.InstallPlan {
        _setStatus(NSLocalizedString("检测到更新资源可能刚被替换，正在重新校验…", comment: "Update install recovery: revalidating after mismatch"))

        let updateVersion = normalizedVersionToken(update.versionString)
        if let latestHash = await fetchLatestReleaseHashForRecovery() {
            let latestVersion = normalizedVersionToken(latestHash.version)
            if latestVersion != updateVersion {
                let latest = try await latestUpdateInfo(synchronizedWith: latestHash)
                try UpdateHashRecordStore.persist(update: latest)
                availableUpdate = latest
                _setStatus(NSLocalizedString("检测到新版本，请重新确认后再更新。", comment: "Update version changed, reconfirm"))
                requestUpdatePromptRefresh(latest)
                throw UpdateError.updateVersionChangedRequiresConfirmation(newTag: latest.tag)
            }

            if !matchesIntegrity(update, latestHash: latestHash) {
                let latest = try await latestUpdateInfo(synchronizedWith: latestHash)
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
                progress: progress,
                enforceCodeSign: enforceCodeSign
            )
        } catch let error as UpdateError {
            switch error {
            case .downloadedFileSizeMismatch, .downloadedFileHashMismatch:
                if let latestHash = await fetchLatestReleaseHashForRecovery() {
                    let latestVersion = normalizedVersionToken(latestHash.version)
                    if latestVersion != updateVersion {
                        let latest = try await latestUpdateInfo(synchronizedWith: latestHash)
                        try UpdateHashRecordStore.persist(update: latest)
                        availableUpdate = latest
                        _setStatus(NSLocalizedString("检测到新版本，请重新确认后再更新。", comment: "Update version changed, reconfirm"))
                        requestUpdatePromptRefresh(latest)
                        throw UpdateError.updateVersionChangedRequiresConfirmation(newTag: latest.tag)
                    }

                    if !matchesIntegrity(update, latestHash: latestHash) {
                        let latest = try await latestUpdateInfo(synchronizedWith: latestHash)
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
                apiBaseURLs: updateProxyBaseURLs
            )
        } catch {
            logger.error("重新拉取更新摘要失败：\((error as NSError).localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func latestUpdateInfo(synchronizedWith latestHash: UpdaterCore.ReleaseHashInfo) async throws -> UpdateInfo {
        let latestVersion = normalizedVersionToken(latestHash.version)
        let latest = try await UpdaterCore.fetchLatestUpdateInfoWithFallback(
            owner: owner,
            repo: repo,
            includePrereleases: includePrereleases,
            expectedDMGName: "Deck.dmg",
            apiBaseURLs: updateProxyBaseURLs
        )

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
            apiBaseURLs: updateProxyBaseURLs
        )

        let latestVersion = normalizedVersionToken(latestHash.version)
        if latestVersion != localVersion {
            let latest = try await latestUpdateInfo(synchronizedWith: latestHash)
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

// MARK: - Core

private enum UpdaterCore {

    // MARK: Local app info

    static func localAppVersion() throws -> SemVer {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, let ver = SemVer.extract(from: raw) else {
            throw UpdateError.invalidLocalVersion(raw ?? "nil")
        }
        return ver
    }

    static func currentAppURL() -> URL {
        // Use resolved symlinks for a stable on-disk path.
        Bundle.main.bundleURL.resolvingSymlinksInPath()
    }

    static func isAppTranslocated(_ url: URL) -> Bool {
        // Heuristic: App Translocation paths usually contain "AppTranslocation".
        url.path.contains("AppTranslocation")
    }

    static func cleanupUpdateArtifactsForCurrentVersion() -> Bool {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty else { return false }
        let currentVersion = normalizedVersionPrefix(from: raw)

        let fm = FileManager.default
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let updatesDir = base
            .appendingPathComponent("Deck", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)

        guard let contents = try? fm.contentsOfDirectory(
            at: updatesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }

        var removedCurrentVersion = false
        for url in contents {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDirectory else { continue }
            let name = url.lastPathComponent

            if name.hasPrefix("unknown-") {
                try? fm.removeItem(at: url)
                continue
            }

            if let foundVersion = normalizedVersionPrefix(from: name) {
                if let currentVersion, foundVersion == currentVersion {
                    removedCurrentVersion = true
                }
                try? fm.removeItem(at: url)
            }
        }

        return removedCurrentVersion
    }

    static func cleanupOldAppBackupsInApplications() -> Int {
        let fm = FileManager.default
        let appName = currentAppURL().lastPathComponent
        let appsDir = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let basePrefix = ".\(appName).old"

        guard let contents = try? fm.contentsOfDirectory(
            at: appsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return 0
        }

        var removed = 0
        for url in contents {
            let name = url.lastPathComponent
            guard name == basePrefix || name.hasPrefix(basePrefix + ".") else { continue }
            do {
                try fm.removeItem(at: url)
                removed += 1
            } catch {
                continue
            }
        }

        return removed
    }

    static func normalizedVersionComponent(from raw: String) -> String {
        if let version = normalizedVersionPrefix(from: raw) {
            return version
        }

        let filtered = raw.filter { $0.isNumber || $0 == "." }
        return filtered.isEmpty ? "unknown" : filtered
    }

    static func normalizedVersionPrefix(from raw: String) -> String? {
        if let semver = SemVer.extract(from: raw) {
            return semver.description
        }

        let pattern = "\\d+\\.\\d+(?:\\.\\d+)?"
        guard let range = raw.range(of: pattern, options: [.regularExpression]) else {
            return nil
        }
        return String(raw[range])
    }

    // MARK: GitHub

    static func fetchLatestUpdateInfo(
        owner: String,
        repo: String,
        includePrereleases: Bool,
        expectedDMGName: String,
        apiBaseURL: URL
    ) async throws -> UpdateInfo {

        if !includePrereleases {
            if let latest = try? await fetchLatestUpdateInfoFromLatest(
                owner: owner,
                repo: repo,
                expectedDMGName: expectedDMGName,
                apiBaseURL: apiBaseURL
            ) {
                return latest
            }
        }

        let releases = try await GitHubAPI.listReleases(owner: owner, repo: repo, baseURL: apiBaseURL)

        // Filter & parse versions; pick the highest SemVer.
        var best: (release: GitHubRelease, version: SemVer, dmg: GitHubAsset)? = nil

        for r in releases {
            if r.draft { continue }
            if !includePrereleases, r.prerelease { continue }

            // Smart version extraction: prefer tag_name, fallback to name.
            guard let ver = SemVer.extract(from: r.tagName) ?? r.name.flatMap(SemVer.extract(from:)) else {
                continue
            }

            // Pick a dmg asset. Prefer exact expected name; else any *.dmg
            guard let dmg = selectDMGAsset(from: r.assets, expectedName: expectedDMGName) else {
                continue
            }

            if let bestExisting = best {
                if ver > bestExisting.version {
                    best = (r, ver, dmg)
                } else if ver == bestExisting.version {
                    // Tie-breaker: publishedAt newer wins
                    let t1 = r.publishedAt ?? .distantPast
                    let t2 = bestExisting.release.publishedAt ?? .distantPast
                    if t1 > t2 { best = (r, ver, dmg) }
                }
            } else {
                best = (r, ver, dmg)
            }
        }

        guard let best else {
            throw UpdateError.noValidReleaseFound
        }

        guard let releaseURL = URL(string: best.release.htmlURL),
              let downloadURL = URL(string: best.dmg.browserDownloadURL) else {
            throw UpdateError.invalidReleaseURL
        }

        guard let safeAssetName = normalizedDMGAssetName(best.dmg.name) else {
            throw UpdateError.invalidAssetName(best.dmg.name)
        }

        guard let assetSHA256 = normalizedSHA256(
            from: best.dmg.sha256 ?? best.dmg.digest ?? best.release.sha256 ?? best.release.digest
        ) else {
            throw UpdateError.missingReleaseSHA256(best.release.tagName)
        }

        let versionTag = normalizedVersionPrefix(from: best.release.tagName) ?? best.version.description

        return UpdateInfo(
            version: best.version,
            tag: best.release.tagName,
            releasePageURL: releaseURL,
            downloadURL: downloadURL,
            releaseNotes: best.release.body,
            publishedAt: best.release.publishedAt,
            assetName: safeAssetName,
            assetSHA256: assetSHA256,
            assetSize: best.dmg.size ?? best.release.size,
            assetVersionTag: versionTag
        )
    }

    static func fetchLatestUpdateInfoWithFallback(
        owner: String,
        repo: String,
        includePrereleases: Bool,
        expectedDMGName: String,
        apiBaseURLs: [URL]
    ) async throws -> UpdateInfo {
        var lastError: Error?
        for baseURL in apiBaseURLs {
            do {
                return try await fetchLatestUpdateInfo(
                    owner: owner,
                    repo: repo,
                    includePrereleases: includePrereleases,
                    expectedDMGName: expectedDMGName,
                    apiBaseURL: baseURL
                )
            } catch {
                lastError = error
                continue
            }
        }

        throw lastError ?? UpdateError.noValidReleaseFound
    }

    private static func fetchLatestUpdateInfoFromLatest(
        owner: String,
        repo: String,
        expectedDMGName: String,
        apiBaseURL: URL
    ) async throws -> UpdateInfo {
        let latest = try await GitHubAPI.fetchLatestRelease(owner: owner, repo: repo, baseURL: apiBaseURL)
        guard let ver = SemVer.extract(from: latest.tagName) ?? latest.name.flatMap(SemVer.extract(from:)) else {
            throw UpdateError.noValidReleaseFound
        }

        guard let dmg = selectDMGAsset(from: latest.assets, expectedName: expectedDMGName) else {
            throw UpdateError.noValidReleaseFound
        }

        guard let releaseURL = URL(string: latest.htmlURL),
              let downloadURL = URL(string: dmg.browserDownloadURL) else {
            throw UpdateError.invalidReleaseURL
        }

        guard let safeAssetName = normalizedDMGAssetName(dmg.name) else {
            throw UpdateError.invalidAssetName(dmg.name)
        }

        guard let assetSHA256 = normalizedSHA256(from: dmg.sha256 ?? dmg.digest ?? latest.sha256 ?? latest.digest) else {
            throw UpdateError.missingReleaseSHA256(latest.tagName)
        }

        let versionTag = normalizedVersionPrefix(from: latest.tagName) ?? ver.description

        return UpdateInfo(
            version: ver,
            tag: latest.tagName,
            releasePageURL: releaseURL,
            downloadURL: downloadURL,
            releaseNotes: latest.body,
            publishedAt: latest.publishedAt,
            assetName: safeAssetName,
            assetSHA256: assetSHA256,
            assetSize: dmg.size ?? latest.size,
            assetVersionTag: versionTag
        )
    }

    static func fetchLatestReleaseHashWithFallback(
        owner: String,
        repo: String,
        apiBaseURLs: [URL]
    ) async throws -> ReleaseHashInfo {
        var lastError: Error?
        for baseURL in apiBaseURLs {
            do {
                return try await fetchLatestReleaseHash(
                    owner: owner,
                    repo: repo,
                    apiBaseURL: baseURL
                )
            } catch {
                lastError = error
                continue
            }
        }

        throw lastError ?? UpdateError.noValidReleaseFound
    }

    static func fetchLatestReleaseHash(
        owner: String,
        repo: String,
        apiBaseURL: URL
    ) async throws -> ReleaseHashInfo {
        let payload = try await GitHubAPI.fetchLatestReleaseHash(owner: owner, repo: repo, baseURL: apiBaseURL)
        guard let sha = normalizedSHA256(from: payload.sha256) else {
            throw UpdateError.invalidReleaseSHA256(payload.sha256)
        }

        guard let safeAssetName = normalizedDMGAssetName(payload.assetName) else {
            throw UpdateError.invalidAssetName(payload.assetName)
        }

        let version = normalizedVersionPrefix(from: payload.version) ?? payload.version
        return ReleaseHashInfo(
            version: version,
            sha256: sha,
            size: payload.size,
            assetName: safeAssetName
        )
    }

    private static func selectDMGAsset(from assets: [GitHubAsset], expectedName: String) -> GitHubAsset? {
        if let exact = assets.first(where: { $0.name.caseInsensitiveCompare(expectedName) == .orderedSame }) {
            return exact
        }
        // fallback: any *.dmg (case-insensitive)
        return assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
    }

    // MARK: Install Plan

    struct InstallPlan {
        let workDir: URL
        let scriptURL: URL
        let arguments: [String]
        let requiresAdmin: Bool
    }

    struct ReleaseHashInfo: Sendable {
        let version: String
        let sha256: String
        let size: Int64?
        let assetName: String
    }

    static func downloadAndPrepareInstallPlan(
        for update: UpdateInfo,
        downloadURLOverride: URL? = nil,
        progress: (@Sendable (Double) -> Void)? = nil,
        enforceCodeSign: Bool = true
    ) async throws -> InstallPlan {
        let workDir = try makeWorkDir(version: update.versionString)
        guard let safeAssetName = normalizedDMGAssetName(update.assetName) else {
            throw UpdateError.invalidAssetName(update.assetName)
        }
        let dmgURL = workDir.appendingPathComponent(safeAssetName, isDirectory: false)

        try await downloadFile(from: downloadURLOverride ?? update.downloadURL, to: dmgURL, progress: progress)
        try verifyDownloadedDMGIntegrity(
            dmgURL: dmgURL,
            expectedSHA256: update.assetSHA256,
            expectedSize: update.assetSize
        )

        let mounted = try mountDMG(dmgURL: dmgURL)
        defer { try? detachDMG(devEntry: mounted.devEntry) }

        let currentApp = currentAppURL()
        let currentAppName = currentApp.lastPathComponent // e.g. "Deck.app"
        let appInDMG = try findAppBundle(in: mounted.mountPoint, preferredName: currentAppName)

        let stagedDir = workDir.appendingPathComponent("staged", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedDir, withIntermediateDirectories: true)
        let stagedApp = stagedDir.appendingPathComponent(currentAppName, isDirectory: true)
        try copyAppBundle(from: appInDMG, to: stagedApp)

        // 5) Detach DMG ASAP (reduce “busy” failures)
        try? detachDMG(devEntry: mounted.devEntry)

        // 6) Verify new build identity (Team ID + Bundle ID)
        try verifyBundleIdMatchesCurrent(newAppURL: stagedApp, currentAppURL: currentApp)
        if enforceCodeSign {
            try verifyCodeSignatureStrict(appURL: currentApp)
            try verifyCodeSignatureStrict(appURL: stagedApp)
            try verifySignatureMatchesCurrent(newAppURL: stagedApp, currentAppURL: currentApp)
        }

        let scriptURL = try writeInstallScript(workDir: workDir, enforceCodeSign: enforceCodeSign)

        // 8) Decide whether we need admin privileges (destination folder not writable)
        let destApp = currentApp
        let destDir = destApp.deletingLastPathComponent()
        let requiresAdmin = !FileManager.default.isWritableFile(atPath: destDir.path)

        // Arguments the script expects:
        // 1) current PID
        // 2) destination app path
        // 3) staged app path
        // 4) workDir path (for logging / cleanup)
        let args: [String] = [
            String(getpid()),
            destApp.path,
            stagedApp.path,
            workDir.path
        ]

        return InstallPlan(workDir: workDir, scriptURL: scriptURL, arguments: args, requiresAdmin: requiresAdmin)
    }

    static func makeWorkDir(version: String) throws -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let safeVersion = normalizedVersionComponent(from: version)
        let uuid = UUID().uuidString
        let dir = base
            .appendingPathComponent("Deck", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
            .appendingPathComponent("\(safeVersion)-\(uuid)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func cacheBustedURL(from url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }

        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "deck_cache_bust", value: UUID().uuidString))
        components.queryItems = items
        return components.url ?? url
    }

    // MARK: Download

    static func downloadFile(
        from url: URL,
        to destination: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }

        let partialURL = destination.appendingPathExtension("part")
        let existingSize = fileSize(at: partialURL)

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60 * 10
        config.waitsForConnectivity = true
        let delegate = DataDownloadDelegate(
            partialURL: partialURL,
            startingOffset: existingSize,
            progress: progress
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.setValue("DeckUpdater/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        if existingSize > 0 {
            req.setValue("bytes=\(existingSize)-", forHTTPHeaderField: "Range")
        }

        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            delegate.continuation = continuation
            let task = session.dataTask(with: req)
            task.resume()
        }

        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: partialURL, to: destination)
    }

    static func waitForFile(at url: URL, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: url.path) {
                return true
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func fileSize(at url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func verifyDownloadedDMGIntegrity(
        dmgURL: URL,
        expectedSHA256: String,
        expectedSize: Int64?
    ) throws {
        if let expectedSize {
            let actualSize = fileSize(at: dmgURL)
            guard actualSize == expectedSize else {
                throw UpdateError.downloadedFileSizeMismatch(expected: expectedSize, got: actualSize)
            }
        }

        let actualSHA256 = try fileSHA256Hex(at: dmgURL)
        guard actualSHA256.caseInsensitiveCompare(expectedSHA256) == .orderedSame else {
            throw UpdateError.downloadedFileHashMismatch(expected: expectedSHA256, got: actualSHA256)
        }
    }

    static func fileSHA256Hex(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func normalizedSHA256(from raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }

        if value.lowercased().hasPrefix("sha256:") {
            value = String(value.dropFirst("sha256:".count))
        }

        value = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard value.count == 64 else { return nil }
        guard value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdef").contains($0) }) else {
            return nil
        }
        return value
    }

    static func normalizedDMGAssetName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let name = URL(fileURLWithPath: trimmed).lastPathComponent
        guard name.lowercased().hasSuffix(".dmg") else { return nil }
        guard !name.contains("/") && !name.contains(":") else { return nil }
        return name
    }

    final class DataDownloadDelegate: NSObject, @unchecked Sendable, URLSessionDataDelegate {
        let partialURL: URL
        let startingOffset: Int64
        let progress: (@Sendable (Double) -> Void)?

        var continuation: CheckedContinuation<URL, Error>?
        var response: URLResponse?

        private var fileHandle: FileHandle?
        private var expectedTotalBytes: Int64?
        private var baseOffset: Int64
        private var bytesWritten: Int64 = 0
        private var hasResumed = false

        init(partialURL: URL, startingOffset: Int64, progress: (@Sendable (Double) -> Void)?) {
            self.partialURL = partialURL
            self.startingOffset = startingOffset
            self.progress = progress
            self.baseOffset = startingOffset
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            self.response = response
            guard let http = response as? HTTPURLResponse else {
                completionHandler(.cancel)
                finish(.failure(URLError(.badServerResponse)))
                return
            }

            let status = http.statusCode
            if !(200...299).contains(status) {
                if status == 416,
                   let total = Self.parseTotalBytes(from: http.value(forHTTPHeaderField: "Content-Range")),
                   total <= startingOffset,
                   FileManager.default.fileExists(atPath: partialURL.path) {
                    expectedTotalBytes = total
                    progress?(1.0)
                    completionHandler(.cancel)
                    finish(.success(partialURL))
                    return
                }

                completionHandler(.cancel)
                finish(.failure(UpdateError.httpError(status)))
                return
            }

            if status == 200 && startingOffset > 0 {
                baseOffset = 0
                try? FileManager.default.removeItem(at: partialURL)
            } else {
                baseOffset = startingOffset
            }

            if !FileManager.default.fileExists(atPath: partialURL.path) {
                FileManager.default.createFile(atPath: partialURL.path, contents: nil)
            }

            do {
                fileHandle = try FileHandle(forWritingTo: partialURL)
                if baseOffset > 0 {
                    try fileHandle?.seekToEnd()
                }
            } catch {
                completionHandler(.cancel)
                finish(.failure(error))
                return
            }

            expectedTotalBytes = Self.totalBytes(from: http, response: response, baseOffset: baseOffset)
            if let total = expectedTotalBytes, total > 0, baseOffset > 0 {
                progress?(Double(baseOffset) / Double(total))
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            do {
                try fileHandle?.write(contentsOf: data)
            } catch {
                dataTask.cancel()
                finish(.failure(error))
                return
            }

            bytesWritten += Int64(data.count)
            if let total = expectedTotalBytes, total > 0 {
                let written = baseOffset + bytesWritten
                progress?(Double(written) / Double(total))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            try? fileHandle?.close()
            fileHandle = nil

            if let error {
                finish(.failure(error))
            } else {
                finish(.success(partialURL))
            }
        }

        private func finish(_ result: Result<URL, Error>) {
            guard !hasResumed else { return }
            hasResumed = true
            switch result {
            case .success(let url):
                continuation?.resume(returning: url)
            case .failure(let error):
                continuation?.resume(throwing: error)
            }
        }

        private static func totalBytes(
            from http: HTTPURLResponse,
            response: URLResponse,
            baseOffset: Int64
        ) -> Int64? {
            if let total = parseTotalBytes(from: http.value(forHTTPHeaderField: "Content-Range")) {
                return total
            }
            let expected = response.expectedContentLength
            if expected > 0 {
                return baseOffset + Int64(expected)
            }
            return nil
        }

        private static func parseTotalBytes(from contentRange: String?) -> Int64? {
            guard let contentRange, !contentRange.isEmpty else { return nil }
            guard let slashIndex = contentRange.lastIndex(of: "/") else { return nil }
            let totalPart = contentRange[contentRange.index(after: slashIndex)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Int64(totalPart)
        }
    }

    // MARK: DMG

    struct MountedDMG {
        let mountPoint: URL
        let devEntry: String
    }

    static func mountDMG(dmgURL: URL) throws -> MountedDMG {
        let result = try runProcess(
            "/usr/bin/hdiutil",
            [
                "attach",
                "-nobrowse",
                "-readonly",
                "-noautoopen",
                "-plist",
                dmgURL.path
            ]
        )

        guard result.exitCode == 0 else {
            throw UpdateError.processFailed("hdiutil attach", result)
        }

        guard let data = result.stdoutData else {
            throw UpdateError.invalidHdiutilOutput
        }

        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = plist as? [String: Any],
              let entities = dict["system-entities"] as? [[String: Any]] else {
            throw UpdateError.invalidHdiutilOutput
        }

        var mountPoint: String?
        var devEntry: String?

        for e in entities {
            if mountPoint == nil, let mp = e["mount-point"] as? String { mountPoint = mp }
            if devEntry == nil, let dev = e["dev-entry"] as? String { devEntry = dev }
        }

        guard let mp = mountPoint, let dev = devEntry else {
            throw UpdateError.invalidHdiutilOutput
        }

        return MountedDMG(mountPoint: URL(fileURLWithPath: mp), devEntry: dev)
    }

    static func detachDMG(devEntry: String) throws {
        let result = try runProcess("/usr/bin/hdiutil", ["detach", devEntry, "-force"])
        // hdiutil detach sometimes returns non-zero if already detached; ignore common cases.
        if result.exitCode != 0 {
            // best effort
        }
    }

    // MARK: Find & copy app

    static func findAppBundle(in mountPoint: URL, preferredName: String) throws -> URL {
        // First: try top-level match
        let fm = FileManager.default
        let top = try fm.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])

        if let exact = top.first(where: { $0.lastPathComponent.caseInsensitiveCompare(preferredName) == .orderedSame }) {
            return exact
        }

        let appsTop = top.filter { $0.pathExtension.lowercased() == "app" }
        if let first = appsTop.first {
            return first
        }

        // Fallback: search 2-level deep (still minimal)
        for url in top where url.hasDirectoryPath {
            let sub = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            if let exact = sub.first(where: { $0.lastPathComponent.caseInsensitiveCompare(preferredName) == .orderedSame }) {
                return exact
            }
            if let anyApp = sub.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return anyApp
            }
        }

        throw UpdateError.appNotFoundInDMG
    }

    static func copyAppBundle(from src: URL, to dst: URL) throws {
        if FileManager.default.fileExists(atPath: dst.path) {
            try FileManager.default.removeItem(at: dst)
        }
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Use ditto for reliable app bundle copy
        let result = try runProcess("/usr/bin/ditto", [src.path, dst.path])
        if result.exitCode != 0 {
            throw UpdateError.processFailed("ditto", result)
        }
    }

    // MARK: Signature verification

    static func verifyBundleIdMatchesCurrent(newAppURL: URL, currentAppURL: URL) throws {
        let currentBundleID = Bundle(url: currentAppURL)?.bundleIdentifier
        let newBundleID = Bundle(url: newAppURL)?.bundleIdentifier
        if let currentBundleID, let newBundleID, currentBundleID != newBundleID {
            throw UpdateError.bundleIdMismatch(expected: currentBundleID, got: newBundleID)
        }
    }

    static func verifySignatureMatchesCurrent(newAppURL: URL, currentAppURL: URL) throws {
        // Team ID check (best protection without Sparkle/DSA)
        guard let currentTeam = signingTeamIdentifier(appURL: currentAppURL), !currentTeam.isEmpty else {
            throw UpdateError.missingSigningTeamIdentifier(target: "当前应用")
        }
        guard let newTeam = signingTeamIdentifier(appURL: newAppURL), !newTeam.isEmpty else {
            throw UpdateError.missingSigningTeamIdentifier(target: "更新包")
        }
        if currentTeam != newTeam {
            throw UpdateError.teamIdMismatch(expected: currentTeam, got: newTeam)
        }
    }

    static func verifyCodeSignatureStrict(appURL: URL) throws {
        let result = try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", appURL.path])
        guard result.exitCode == 0 else {
            throw UpdateError.processFailed("codesign --verify --deep --strict", result)
        }
    }

    static func signingTeamIdentifier(appURL: URL) -> String? {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let staticCode else { return nil }

        var info: CFDictionary?
        let copyStatus = SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        guard copyStatus == errSecSuccess, let dict = info as? [CFString: Any] else { return nil }

        return dict[kSecCodeInfoTeamIdentifier] as? String
    }

    // MARK: Install script

    static func writeInstallScript(workDir: URL, enforceCodeSign: Bool) throws -> URL {
        let scriptURL = workDir.appendingPathComponent("install.sh", isDirectory: false)
        let codesignLine = enforceCodeSign
        ? "        /usr/bin/codesign --verify --deep --strict \"$NEW_TMP\""
        : "        echo \"[DeckUpdate] codesign verify skipped\""

        let script = """
        #!/bin/bash
        set -euo pipefail

        PID="$1"
        DEST_APP="$2"
        STAGED_APP="$3"
        WORK_DIR="$4"

        LOG_FILE="$WORK_DIR/install.log"
        /bin/mkdir -p "$WORK_DIR"
        exec >"$LOG_FILE" 2>&1

        echo "[DeckUpdate] start: $(/bin/date)"
        echo "[DeckUpdate] pid=$PID"
        echo "[DeckUpdate] dest=$DEST_APP"
        echo "[DeckUpdate] staged=$STAGED_APP"
        echo "[DeckUpdate] workdir=$WORK_DIR"
        /usr/bin/touch "$WORK_DIR/started"

        DEST_DIR="$(/usr/bin/dirname "$DEST_APP")"
        APP_NAME="$(/usr/bin/basename "$DEST_APP")"
        EXEC_NAME="${APP_NAME%.app}"

        # Wait for the app process to exit (self-replacement)
        if [[ "$PID" != "0" ]]; then
          echo "[DeckUpdate] waiting for app to exit..."
          WAITED=0
          while /bin/kill -0 "$PID" 2>/dev/null; do
            if /bin/ps -p "$PID" -o comm= 2>/dev/null | /usr/bin/grep -qv "$EXEC_NAME"; then
              echo "[DeckUpdate] pid reused, continue"
              break
            fi
            /bin/sleep 0.2
            WAITED=$((WAITED+1))
            if [[ "$WAITED" -ge 150 ]]; then
              echo "[DeckUpdate] WARNING: app still running, continuing anyway"
              break
            fi
          done
        fi

        if [[ ! -d "$STAGED_APP" ]]; then
          echo "[DeckUpdate] ERROR: staged app not found"
          exit 2
        fi

        NEW_TMP="$DEST_DIR/.${APP_NAME}.new.$(/usr/bin/uuidgen)"
        BACKUP="$DEST_DIR/.${APP_NAME}.old.$(/bin/date +%s)"
        FAILED_MARK="$WORK_DIR/failed"
        DONE_MARK="$WORK_DIR/done"

        relaunch_existing_app() {
          if /usr/bin/open -n "$DEST_APP"; then
            return 0
          fi
          APP_EXEC="$DEST_APP/Contents/MacOS/$EXEC_NAME"
          if [[ -x "$APP_EXEC" ]]; then
            "$APP_EXEC" >/dev/null 2>&1 &
            return 0
          fi
          return 1
        }

        cleanup_on_error() {
          EXIT_CODE="$?"
          echo "[DeckUpdate] ERROR: install failed, attempting rollback..."
          if [[ -d "$BACKUP" && ! -d "$DEST_APP" ]]; then
            /bin/mv "$BACKUP" "$DEST_APP" || true
          fi
          /bin/rm -rf "$NEW_TMP" || true
          /usr/bin/touch "$FAILED_MARK" || true
          if [[ -d "$DEST_APP" ]]; then
            echo "[DeckUpdate] relaunch existing app after failure"
            relaunch_existing_app || true
          fi
          echo "[DeckUpdate] rollback done"
          exit "$EXIT_CODE"
        }
        trap cleanup_on_error ERR

        echo "[DeckUpdate] copying to temp: $NEW_TMP"
        /usr/bin/ditto "$STAGED_APP" "$NEW_TMP"

        echo "[DeckUpdate] codesign verify"
        \(codesignLine)

        echo "[DeckUpdate] clear quarantine (temp)"
        /usr/bin/xattr -r -d com.apple.quarantine "$NEW_TMP" || true

        echo "[DeckUpdate] swap"
        if [[ -d "$DEST_APP" ]]; then
          /bin/mv "$DEST_APP" "$BACKUP"
        fi
        /bin/mv "$NEW_TMP" "$DEST_APP"

        echo "[DeckUpdate] clear quarantine (final)"
        /usr/bin/xattr -r -d com.apple.quarantine "$DEST_APP" || true

        echo "[DeckUpdate] relaunch"
        relaunch_existing_app || true

        # Optional: keep backup for rollback. Comment out if you want to auto-delete.
        # /bin/rm -rf "$BACKUP" || true

        /usr/bin/touch "$DONE_MARK" || true
        echo "[DeckUpdate] done: $(/bin/date)"
        exit 0
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    static func launchInstallScript(scriptURL: URL, arguments: [String], requiresAdmin: Bool) throws {
        if requiresAdmin {
            // Run via AppleScript with admin privileges (will prompt once).
            // IMPORTANT: background with '&' so osascript returns immediately and the app can quit.
            let quotedCommand = ([ "/bin/bash", scriptURL.path ] + arguments)
                .map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
                .joined(separator: " ")

            // Avoid writing to a predictable /tmp path (symlink/race risk). Use mktemp for a unique, root-created log file.
            let cmd = "umask 077; LOG=$(/usr/bin/mktemp -t deck_update.XXXXXX); "
                + quotedCommand
                + " >\"$LOG\" 2>&1 &"

            let appleScript = #"do shell script "\#(escapeForAppleScript(cmd))" with administrator privileges"#
            _ = try runProcess("/usr/bin/osascript", ["-e", appleScript])
            return
        }

        let p = Process()
        p.executableURL = scriptURL
        p.arguments = arguments
        // Detach output (script writes its own log)
        p.standardOutput = nil
        p.standardError = nil
        try p.run()
    }

    // MARK: Process helpers

    nonisolated struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let stdoutData: Data?
        let stderrData: Data?
    }

    nonisolated static func runProcess(_ launchPath: String, _ args: [String]) throws -> ProcessResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args

        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading

        // Read stdout/stderr concurrently to avoid deadlocks if either pipe fills up.
        let maxCaptureBytes = 1 * 1024 * 1024  // 1 MB per stream
        nonisolated final class PipeCaptureBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _outData: Data?
            private var _errData: Data?

            func setOutData(_ data: Data?) {
                lock.lock()
                _outData = data
                lock.unlock()
            }

            func setErrData(_ data: Data?) {
                lock.lock()
                _errData = data
                lock.unlock()
            }

            var snapshot: (outData: Data?, errData: Data?) {
                lock.lock()
                defer { lock.unlock() }
                return (_outData, _errData)
            }
        }

        let capturedData = PipeCaptureBox()

        let readAllDataCapped: @Sendable (FileHandle, Int) -> Data? = { handle, maxBytes in
            var stored = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                if stored.count < maxBytes {
                    let remaining = maxBytes - stored.count
                    if remaining > 0 {
                        stored.append(chunk.prefix(remaining))
                    }
                }
                // Drain fully even after hitting cap to avoid blocking the child process.
            }
            return stored.isEmpty ? nil : stored
        }

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = readAllDataCapped(outHandle, maxCaptureBytes)
            capturedData.setOutData(data)
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = readAllDataCapped(errHandle, maxCaptureBytes)
            capturedData.setErrData(data)
            group.leave()
        }

        try p.run()
        p.waitUntilExit()
        group.wait()

        try? outHandle.close()
        try? errHandle.close()

        let (outData, errData) = capturedData.snapshot
        let outStr = outData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let errStr = errData.flatMap { String(data: $0, encoding: .utf8) } ?? ""

        return ProcessResult(
            exitCode: p.terminationStatus,
            stdout: outStr,
            stderr: errStr,
            stdoutData: outData,
            stderrData: errData
        )
    }

    static func shellQuote(_ s: String) -> String {
        // Safe single-quote for bash/sh: ' -> '\'' pattern
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func escapeForAppleScript(_ s: String) -> String {
        // Escape backslash and double quotes for AppleScript string literal
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

// MARK: - SemVer

struct SemVer: Comparable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
    }

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    /// Robust extraction:
    /// - Works for: "v1.2.3", "V1.2.3", "V.1.2.3.", "release-1.2.3-beta", "1.2"
    /// - If only "1.2" is found, patch defaults to 0.
    static func extract(from any: String) -> SemVer? {
        let s = any.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        let chars = Array(s)
        var i = 0

        func readNumber(from idx: inout Int) -> Int? {
            var value = 0
            var hasDigit = false
            while idx < chars.count, let digit = chars[idx].wholeNumberValue {
                hasDigit = true
                value = value * 10 + digit
                idx += 1
            }
            return hasDigit ? value : nil
        }

        while i < chars.count {
            if chars[i].wholeNumberValue == nil {
                i += 1
                continue
            }

            var j = i
            guard let major = readNumber(from: &j) else { i += 1; continue }
            guard j < chars.count, chars[j] == "." else { i += 1; continue }
            j += 1
            guard j < chars.count, chars[j].wholeNumberValue != nil else { i += 1; continue }
            guard let minor = readNumber(from: &j) else { i += 1; continue }

            var patch = 0
            if j < chars.count, chars[j] == "." {
                j += 1
                if j < chars.count, chars[j].wholeNumberValue != nil, let p = readNumber(from: &j) {
                    patch = p
                } else {
                    // "1.2." -> treat patch=0
                    patch = 0
                }
            }

            return SemVer(major, minor, patch)
        }

        return nil
    }
}

// MARK: - Persistent Update Hash Record

struct UpdateHashRecordStore {
    private static let schemaVersion = 1
    private static let directoryName = "Deck"
    private static let fileName = "update_hash_record.json"
    private static let signatureSalt = "DeckUpdateHashRecord:v1"

    static func persist(update: UpdateInfo, recordFileURL: URL? = nil) throws {
        let savedAt = Date()
        let record = UpdateHashRecord(
            schemaVersion: schemaVersion,
            version: update.versionString,
            tag: update.tag,
            sha256: update.assetSHA256.lowercased(),
            size: update.assetSize,
            assetName: update.assetName,
            assetVersionTag: update.assetVersionTag,
            releasePageURL: update.releasePageURL.absoluteString,
            downloadURL: update.downloadURL.absoluteString,
            releaseNotes: update.releaseNotes,
            publishedAt: update.publishedAt,
            savedAt: savedAt,
            signature: signature(
                version: update.versionString,
                sha256: update.assetSHA256,
                size: update.assetSize,
                assetName: update.assetName,
                assetVersionTag: update.assetVersionTag,
                savedAt: savedAt
            )
        )

        let recordFileURL = resolvedRecordFileURL(recordFileURL)
        let dir = recordFileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        if FileManager.default.fileExists(atPath: recordFileURL.path) {
            try FileManager.default.removeItem(at: recordFileURL)
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(record)
        try data.write(to: recordFileURL, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: recordFileURL.path)
    }

    static func loadValidatedRecord(recordFileURL: URL? = nil) throws -> UpdateHashRecord? {
        let recordFileURL = resolvedRecordFileURL(recordFileURL)
        guard FileManager.default.fileExists(atPath: recordFileURL.path) else { return nil }
        let data = try Data(contentsOf: recordFileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(UpdateHashRecord.self, from: data)

        guard record.schemaVersion == schemaVersion else {
            throw UpdateError.updateHashRecordCorrupted
        }

        let expectedSignature = signature(
            version: record.version,
            sha256: record.sha256,
            size: record.size,
            assetName: record.assetName,
            assetVersionTag: record.assetVersionTag,
            savedAt: record.savedAt
        )
        guard expectedSignature.caseInsensitiveCompare(record.signature) == .orderedSame else {
            throw UpdateError.updateHashRecordCorrupted
        }
        return record
    }

    private static func resolvedRecordFileURL(_ explicitURL: URL?) -> URL {
        if let explicitURL {
            return explicitURL
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory

        return base
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    private static func signature(
        version: String,
        sha256: String,
        size: Int64?,
        assetName: String,
        assetVersionTag: String,
        savedAt: Date
    ) -> String {
        let payload = [
            signatureSalt,
            version,
            sha256.lowercased(),
            size.map(String.init) ?? "nil",
            assetName,
            assetVersionTag,
            ISO8601DateFormatter().string(from: savedAt)
        ].joined(separator: "|")

        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

struct UpdateHashRecord: Codable {
    let schemaVersion: Int
    let version: String
    let tag: String
    let sha256: String
    let size: Int64?
    let assetName: String
    let assetVersionTag: String
    let releasePageURL: String
    let downloadURL: String
    let releaseNotes: String?
    let publishedAt: Date?
    let savedAt: Date
    let signature: String

    func toUpdateInfo() -> UpdateInfo? {
        guard let semver = SemVer.extract(from: version) else { return nil }
        guard let releaseURL = URL(string: releasePageURL), let downloadURL = URL(string: downloadURL) else {
            return nil
        }

        return UpdateInfo(
            version: semver,
            tag: tag,
            releasePageURL: releaseURL,
            downloadURL: downloadURL,
            releaseNotes: releaseNotes,
            publishedAt: publishedAt,
            assetName: assetName,
            assetSHA256: sha256,
            assetSize: size,
            assetVersionTag: assetVersionTag
        )
    }
}

// MARK: - GitHub API models

private enum GitHubAPI {
    static func listReleases(owner: String, repo: String, baseURL: URL) async throws -> [GitHubRelease] {
        let url = buildURL(
            baseURL: baseURL,
            path: "/repos/\(owner)/\(repo)/releases",
            queryItems: [URLQueryItem(name: "per_page", value: "30")]
        )
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DeckUpdater/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config)

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UpdateError.httpError(http.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([GitHubRelease].self, from: data)
    }

    static func fetchLatestRelease(owner: String, repo: String, baseURL: URL) async throws -> GitHubRelease {
        let url = buildURL(
            baseURL: baseURL,
            path: "/repos/\(owner)/\(repo)/releases/latest",
            queryItems: nil
        )
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DeckUpdater/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config)

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UpdateError.httpError(http.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(GitHubRelease.self, from: data)
    }

    static func fetchLatestReleaseHash(owner: String, repo: String, baseURL: URL) async throws -> ReleaseHashPayload {
        let url = buildURL(
            baseURL: baseURL,
            path: "/repos/\(owner)/\(repo)/releases/latest/sha256",
            queryItems: nil
        )
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DeckUpdater/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config)

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UpdateError.httpError(http.statusCode)
        }

        let decoder = JSONDecoder()
        return try decoder.decode(ReleaseHashPayload.self, from: data)
    }

    private static func buildURL(
        baseURL: URL,
        path: String,
        queryItems: [URLQueryItem]?
    ) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = path
        components?.queryItems = queryItems
        return components?.url ?? baseURL.appendingPathComponent(path)
    }
}

private struct GitHubRelease: Decodable {
    let tagName: String
    let name: String?
    let draft: Bool
    let prerelease: Bool
    let htmlURL: String
    let body: String?
    let publishedAt: Date?
    let assets: [GitHubAsset]
    let sha256: String?
    let digest: String?
    let size: Int64?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case draft
        case prerelease
        case htmlURL = "html_url"
        case body
        case publishedAt = "published_at"
        case assets
        case sha256
        case digest
        case size
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try container.decode(String.self, forKey: .tagName)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        draft = try container.decode(Bool.self, forKey: .draft)
        prerelease = try container.decode(Bool.self, forKey: .prerelease)
        htmlURL = try container.decode(String.self, forKey: .htmlURL)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        publishedAt = try container.decodeIfPresent(Date.self, forKey: .publishedAt)
        assets = try container.decodeIfPresent([GitHubAsset].self, forKey: .assets) ?? []
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        digest = try container.decodeIfPresent(String.self, forKey: .digest)

        if let intSize = try container.decodeIfPresent(Int64.self, forKey: .size) {
            size = intSize
        } else if let stringSize = try container.decodeIfPresent(String.self, forKey: .size),
                  let parsed = Int64(stringSize) {
            size = parsed
        } else {
            size = nil
        }
    }
}

private struct GitHubAsset: Decodable {
    let name: String
    let browserDownloadURL: String
    let sha256: String?
    let digest: String?
    let size: Int64?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case sha256
        case digest
        case size
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        browserDownloadURL = try container.decode(String.self, forKey: .browserDownloadURL)
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        digest = try container.decodeIfPresent(String.self, forKey: .digest)

        if let intSize = try container.decodeIfPresent(Int64.self, forKey: .size) {
            size = intSize
        } else if let stringSize = try container.decodeIfPresent(String.self, forKey: .size),
                  let parsed = Int64(stringSize) {
            size = parsed
        } else {
            size = nil
        }
    }
}

private struct ReleaseHashPayload: Decodable {
    let version: String
    let sha256: String
    let size: Int64?
    let assetName: String

    enum CodingKeys: String, CodingKey {
        case version
        case sha256
        case size
        case assetName
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(String.self, forKey: .version)
        sha256 = try container.decode(String.self, forKey: .sha256)
        assetName = try container.decode(String.self, forKey: .assetName)

        if let intSize = try container.decodeIfPresent(Int64.self, forKey: .size) {
            size = intSize
        } else if let stringSize = try container.decodeIfPresent(String.self, forKey: .size),
                  let parsed = Int64(stringSize) {
            size = parsed
        } else {
            size = nil
        }
    }
}

// MARK: - Errors

private enum UpdateError: LocalizedError {
    case invalidLocalVersion(String)
    case noValidReleaseFound
    case invalidReleaseURL
    case httpError(Int)
    case invalidHdiutilOutput
    case appNotFoundInDMG
    case bundleIdMismatch(expected: String, got: String?)
    case teamIdMismatch(expected: String, got: String?)
    case missingSigningTeamIdentifier(target: String)
    case processFailed(String, UpdaterCore.ProcessResult)
    case translocatedApp
    case installScriptDidNotStart
    case invalidAssetName(String)
    case missingReleaseSHA256(String)
    case invalidReleaseSHA256(String)
    case updateHashRecordMissing
    case updateHashRecordCorrupted
    case updateHashMismatch(local: String, remote: String)
    case updateAssetSizeMismatch(local: Int64, remote: Int64)
    case updateAssetNameMismatch(expected: String, got: String)
    case updateVersionChangedRequiresConfirmation(newTag: String)
    case updateAssetChangedRequiresConfirmation(newTag: String)
    case updateRecordVersionMismatch(expected: String, got: String)
    case updateHashInfoInconsistent(latestVersion: String, detailVersion: String)
    case downloadedFileSizeMismatch(expected: Int64, got: Int64)
    case downloadedFileHashMismatch(expected: String, got: String)
    case downloadedAssetStillPropagating(tag: String)

    var errorDescription: String? {
        switch self {
        case .invalidLocalVersion(let raw):
            return String(
                format: NSLocalizedString("本地版本号解析失败：%@", comment: "Update error: invalid local version"),
                raw
            )
        case .noValidReleaseFound:
            return NSLocalizedString("未找到可用的 Release（缺少可解析版本号或缺少 .dmg 资源）", comment: "Update error: no valid release")
        case .invalidReleaseURL:
            return NSLocalizedString("Release URL/Download URL 无效", comment: "Update error: invalid release URL")
        case .httpError(let code):
            return String(
                format: NSLocalizedString("网络请求失败（HTTP %d）", comment: "Update error: http error"),
                code
            )
        case .invalidHdiutilOutput:
            return NSLocalizedString("DMG 挂载信息解析失败（hdiutil 输出异常）", comment: "Update error: invalid hdiutil output")
        case .appNotFoundInDMG:
            return NSLocalizedString("DMG 中未找到 .app（请检查发布的 DMG 内容）", comment: "Update error: app not found in DMG")
        case .bundleIdMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("更新包 Bundle ID 不匹配（期望 %@，实际 %@）", comment: "Update error: bundle id mismatch"),
                expected,
                got ?? "nil"
            )
        case .teamIdMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("更新包签名 Team ID 不匹配（期望 %@，实际 %@）", comment: "Update error: team id mismatch"),
                expected,
                got ?? "nil"
            )
        case .missingSigningTeamIdentifier(let target):
            return String(
                format: NSLocalizedString("%@缺少可用的签名 Team ID，已阻止更新。", comment: "Update error: missing signing team id"),
                target
            )
        case .processFailed(let name, let result):
            return String(
                format: NSLocalizedString("命令执行失败：%@（code=%d）\n%@", comment: "Update error: process failed"),
                name,
                result.exitCode,
                result.stderr
            )
        case .translocatedApp:
            return NSLocalizedString("当前 Deck 似乎处于 App Translocation（通常是从 DMG/下载目录直接运行）。请把 Deck.app 移到 /Applications 后再更新。", comment: "Update error: translocated app")
        case .installScriptDidNotStart:
            return NSLocalizedString("安装脚本启动失败（未检测到启动标记）。", comment: "Update error: install script did not start")
        case .invalidAssetName(let name):
            return String(
                format: NSLocalizedString("更新资源名称非法：%@", comment: "Update error: invalid asset name"),
                name
            )
        case .missingReleaseSHA256(let version):
            return String(
                format: NSLocalizedString("Release 缺少 SHA-256（版本 %@）", comment: "Update error: release missing sha256"),
                version
            )
        case .invalidReleaseSHA256(let value):
            return String(
                format: NSLocalizedString("SHA-256 格式无效：%@", comment: "Update error: invalid sha256"),
                value
            )
        case .updateHashRecordMissing:
            return NSLocalizedString("未找到本地更新校验记录，请先手动检查更新后再安装。", comment: "Update error: hash record missing")
        case .updateHashRecordCorrupted:
            return NSLocalizedString("本地更新校验记录已损坏或被篡改，请重新检查更新。", comment: "Update error: hash record corrupted")
        case .updateHashMismatch(let local, let remote):
            return String(
                format: NSLocalizedString("更新校验失败：本地 SHA-256 与服务器不一致。\n本地：%@\n服务器：%@", comment: "Update error: sha mismatch"),
                local,
                remote
            )
        case .updateAssetSizeMismatch(let local, let remote):
            return String(
                format: NSLocalizedString("更新校验失败：文件大小不一致（本地记录 %@，服务器 %@）。", comment: "Update error: size mismatch"),
                "\(local)",
                "\(remote)"
            )
        case .updateAssetNameMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("更新校验失败：资源文件名不一致（期望 %@，实际 %@）。", comment: "Update error: asset name mismatch"),
                expected,
                got
            )
        case .updateVersionChangedRequiresConfirmation(let newTag):
            return String(
                format: NSLocalizedString("检测到更新版本已变化，已切换到 %@，请再次确认后更新。", comment: "Update error: version changed"),
                newTag
            )
        case .updateAssetChangedRequiresConfirmation(let newTag):
            return String(
                format: NSLocalizedString("检测到 %@ 的安装包已刷新，请再次确认后更新。", comment: "Update error: asset changed"),
                newTag
            )
        case .updateRecordVersionMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("更新版本校验失败（记录 %@，当前 %@）。请重新检查更新。", comment: "Update error: record version mismatch"),
                expected,
                got
            )
        case .updateHashInfoInconsistent(let latestVersion, let detailVersion):
            return String(
                format: NSLocalizedString("更新接口返回不一致（hash 版本 %@，详情版本 %@）。请稍后重试。", comment: "Update error: hash/detail mismatch"),
                latestVersion,
                detailVersion
            )
        case .downloadedFileSizeMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("下载文件大小校验失败（期望 %@，实际 %@）。", comment: "Update error: downloaded size mismatch"),
                "\(expected)",
                "\(got)"
            )
        case .downloadedFileHashMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("下载文件 SHA-256 校验失败。\n期望：%@\n实际：%@", comment: "Update error: downloaded hash mismatch"),
                expected,
                got
            )
        case .downloadedAssetStillPropagating(let tag):
            return String(
                format: NSLocalizedString("检测到 %@ 的安装包刚更新，下载节点仍在同步。请稍后重新检查更新后再试。", comment: "Update error: asset still propagating"),
                tag
            )
        }
    }
}

enum ReleaseNotesCleaner {
    static func clean(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }

        if text.hasPrefix("<p align=\"center\">") {
            let lines = text.components(separatedBy: .newlines)
            if let dividerIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "---" }) {
                let trimmed = lines[(dividerIndex + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        }

        return text
    }
}
