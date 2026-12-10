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

        // 6) Verify the new build: its bundle ID, and a Developer ID signature that matches its content
        try verifyBundleIdMatchesCurrent(newAppURL: stagedApp, currentAppURL: currentApp)
        try verifyDeveloperIDSignature(appURL: stagedApp)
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
}
