// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum UpdaterCore {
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
        var removedCurrentVersion = false
        for url in updateArtifactDirectories() where !UpdateInstallScript.isInstallInProgress(in: url) {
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
        // Startup can reach cleanup before the installer commits the swap. Keep its rollback bundle.
        guard !updateArtifactDirectories().contains(where: UpdateInstallScript.isInstallInProgress(in:)) else {
            return 0
        }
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

    private static func updateArtifactDirectories() -> [URL] {
        let fm = FileManager.default
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let updatesDir = base
            .appendingPathComponent("Deck", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
        let contents = (try? fm.contentsOfDirectory(
            at: updatesDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return contents.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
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
              let downloadURL = URL(string: best.dmg.browserDownloadURL),
              downloadURL.scheme?.lowercased() == "https" else {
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
        let sigURL = selectSignatureAsset(from: best.release.assets, forDMGName: safeAssetName)
            .flatMap { URL(string: $0.browserDownloadURL) }
            .flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }

        return UpdateInfo(
            version: best.version,
            tag: best.release.tagName,
            releasePageURL: releaseURL,
            downloadURL: downloadURL,
            signatureDownloadURL: sigURL,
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
              let downloadURL = URL(string: dmg.browserDownloadURL),
              downloadURL.scheme?.lowercased() == "https" else {
            throw UpdateError.invalidReleaseURL
        }

        guard let safeAssetName = normalizedDMGAssetName(dmg.name) else {
            throw UpdateError.invalidAssetName(dmg.name)
        }

        guard let assetSHA256 = normalizedSHA256(from: dmg.sha256 ?? dmg.digest ?? latest.sha256 ?? latest.digest) else {
            throw UpdateError.missingReleaseSHA256(latest.tagName)
        }

        let versionTag = normalizedVersionPrefix(from: latest.tagName) ?? ver.description
        let sigURL = selectSignatureAsset(from: latest.assets, forDMGName: safeAssetName)
            .flatMap { URL(string: $0.browserDownloadURL) }
            .flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }

        return UpdateInfo(
            version: ver,
            tag: latest.tagName,
            releasePageURL: releaseURL,
            downloadURL: downloadURL,
            signatureDownloadURL: sigURL,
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
        expectedDMGName: String,
        apiBaseURLs: [URL]
    ) async throws -> ReleaseHashInfo {
        var lastError: Error?
        for baseURL in apiBaseURLs {
            do {
                return try await fetchLatestReleaseHash(
                    owner: owner,
                    repo: repo,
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

    static func fetchLatestReleaseHash(
        owner: String,
        repo: String,
        expectedDMGName: String,
        apiBaseURL: URL
    ) async throws -> ReleaseHashInfo {
        let published: (version: String, sha256: String, size: Int64?, assetName: String)
        if apiBaseURL == GitHubAPI.baseURL {
            // Only the proxy has an address for the hash alone.
            let release = try await GitHubAPI.fetchLatestRelease(owner: owner, repo: repo, baseURL: apiBaseURL)
            guard let dmg = selectDMGAsset(from: release.assets, expectedName: expectedDMGName) else {
                throw UpdateError.noValidReleaseFound
            }
            published = (release.tagName, dmg.digest ?? "", dmg.size, dmg.name)
        } else {
            let payload = try await GitHubAPI.fetchLatestReleaseHash(owner: owner, repo: repo, baseURL: apiBaseURL)
            published = (payload.version, payload.sha256, payload.size, payload.assetName)
        }
        guard let sha = normalizedSHA256(from: published.sha256) else {
            throw UpdateError.invalidReleaseSHA256(published.sha256)
        }

        guard let safeAssetName = normalizedDMGAssetName(published.assetName) else {
            throw UpdateError.invalidAssetName(published.assetName)
        }

        let version = normalizedVersionPrefix(from: published.version) ?? published.version
        return ReleaseHashInfo(
            version: version,
            sha256: sha,
            size: published.size,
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

    private static func selectSignatureAsset(from assets: [GitHubAsset], forDMGName dmgName: String) -> GitHubAsset? {
        let expected = "\(dmgName).sig"
        return assets.first(where: { $0.name.caseInsensitiveCompare(expected) == .orderedSame })
    }

    // MARK: Install Plan

    enum InstallPlan: Sendable {
        case automatic(workDir: URL, scriptURL: URL, arguments: [String])
        case manualDMG(workDir: URL, dmgURL: URL)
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
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> InstallPlan {
        let localVersion = try localAppVersion()
        guard update.version > localVersion else {
            throw UpdateError.updateDowngradeBlocked(current: localVersion.description, candidate: update.versionString)
        }
        guard let signatureURL = update.signatureDownloadURL else {
            throw UpdateError.missingReleaseSignature(update.versionString)
        }

        let workDir = try makeWorkDir(version: update.versionString)
        var keepWorkDir = false
        defer {
            if !keepWorkDir {
                try? FileManager.default.removeItem(at: workDir)
            }
        }

        guard let safeAssetName = normalizedDMGAssetName(update.assetName) else {
            throw UpdateError.invalidAssetName(update.assetName)
        }
        let dmgURL = workDir.appendingPathComponent(safeAssetName, isDirectory: false)
        let sigURL = workDir.appendingPathComponent("\(safeAssetName).sig", isDirectory: false)

        try await downloadFile(
            from: signatureURL,
            to: sigURL,
            expectedSize: nil,
            maxBytes: maxSignatureDownloadBytes,
            progress: nil
        )
        try await downloadFile(
            from: downloadURLOverride ?? update.downloadURL,
            to: dmgURL,
            expectedSize: update.assetSize,
            maxBytes: maxDMGDownloadBytes,
            progress: progress
        )
        try verifyDownloadedDMGIntegrity(
            dmgURL: dmgURL,
            expectedSHA256: update.assetSHA256,
            expectedSize: update.assetSize
        )

        let actualSize = fileSize(at: dmgURL)
        let actualSHA256 = try fileSHA256Hex(at: dmgURL)
        let sigData = try Data(contentsOf: sigURL)
        do {
            _ = try UpdateReleaseSignature.verify(
                envelopeData: sigData,
                expectedVersion: update.versionString,
                expectedFileName: safeAssetName,
                actualSHA256: actualSHA256,
                actualSize: actualSize
            )
        } catch {
            throw UpdateError.invalidReleaseSignature(String(describing: error))
        }

        let mounted = try mountDMG(dmgURL: dmgURL)
        defer { try? detachDMG(devEntry: mounted.devEntry) }

        let currentApp = currentAppURL()
        let currentAppName = currentApp.lastPathComponent // e.g. "Deck.app"
        let appInDMG = try findAppBundle(in: mounted.mountPoint, preferredName: currentAppName)

        let stagedDir = workDir.appendingPathComponent("staged", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedDir, withIntermediateDirectories: true)
        let stagedApp = stagedDir.appendingPathComponent(currentAppName, isDirectory: true)
        try copyAppBundle(from: appInDMG, to: stagedApp)

        // Detach DMG ASAP (reduce "busy" failures)
        try? detachDMG(devEntry: mounted.devEntry)

        // Verify the staged build against pinned Developer ID + Team ID + Bundle ID + monotonic version.
        try verifyBundleIdMatchesCurrent(newAppURL: stagedApp, currentAppURL: currentApp)
        try verifyStagedAppVersion(newAppURL: stagedApp, expectedVersion: update.version, localVersion: localVersion)
        try verifyDeveloperIDSignature(appURL: stagedApp)

        // Never run a privileged root install script from user-writable caches (REL-02 / D02).
        let destApp = currentApp
        let destDir = destApp.deletingLastPathComponent()
        if !FileManager.default.isWritableFile(atPath: destDir.path) {
            try? FileManager.default.removeItem(at: stagedDir)
            keepWorkDir = true
            return .manualDMG(workDir: workDir, dmgURL: dmgURL)
        }

        let scriptURL = try writeInstallScript(workDir: workDir, expectedVersion: update.versionString)

        let args: [String] = [
            String(getpid()),
            destApp.path,
            stagedApp.path,
            workDir.path
        ]

        keepWorkDir = true
        return .automatic(workDir: workDir, scriptURL: scriptURL, arguments: args)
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
}
