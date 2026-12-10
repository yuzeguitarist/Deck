// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Handles deck://install-plugin?id=...&url=... (HTTPS zip → ~/.deck/scripts/{id}/)

import AppKit
import Foundation

private enum PluginStoreInstallError: LocalizedError {
    case missingQueryParameters
    case invalidPluginId
    case requiresHTTPS
    case invalidDownloadURL
    case downloadFailed(String)
    case httpStatus(Int)
    case zipEmptyOrTooLarge(limitBytes: Int)
    /// The download is not a valid zip (e.g. dead link, login required, HTML/JSON error page, or corrupted file).
    case downloadNotValidZipArchive(PluginStoreInvalidZipHint)
    case invalidZipStructure
    /// Magic number check passed but extraction failed (truncated, corrupted, etc.).
    case zipCorruptedOrTruncated
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingQueryParameters:
            return NSLocalizedString("链接缺少 id 或 url 参数。", comment: "Plugin store install: missing query")
        case .invalidPluginId:
            return NSLocalizedString("插件 ID 无效，仅允许小写字母、数字、点、下划线与短横线（最长 64 字符）。", comment: "Plugin store install: bad id")
        case .requiresHTTPS:
            return NSLocalizedString("仅支持 HTTPS 下载地址。", comment: "Plugin store install: https only")
        case .invalidDownloadURL:
            return NSLocalizedString("下载地址无效。", comment: "Plugin store install: bad url")
        case .downloadFailed(let reason):
            return String(format: NSLocalizedString("下载失败：%@", comment: "Plugin store install: download failed"), reason)
        case .httpStatus(let code):
            return String(format: NSLocalizedString("服务器返回错误（HTTP %d）。", comment: "Plugin store install: http"), code)
        case .zipEmptyOrTooLarge(let limit):
            return String(format: NSLocalizedString("插件包无效或超过大小上限（%d MB）。", comment: "Plugin store install: zip size"), limit / (1024 * 1024))
        case .downloadNotValidZipArchive(let hint):
            return hint.localizedDescription
        case .invalidZipStructure:
            return NSLocalizedString("插件包结构无效：请使用 zip 根目录含 manifest.json，或仅包含一个插件子文件夹。", comment: "Plugin store install: bad zip")
        case .zipCorruptedOrTruncated:
            return NSLocalizedString(
                "插件包已损坏或下载不完整，无法解压。请检查网络后重试，或确认商店下载链接仍有效。",
                comment: "Plugin store install: zip corrupt"
            )
        case .installFailed(let reason):
            return String(format: NSLocalizedString("安装失败：%@", comment: "Plugin store install: install failed"), reason)
        }
    }
}

/// Classifies non-zip content from the file header so users get a clear message instead of raw unzip errors.
private nonisolated enum PluginStoreInvalidZipHint {
    case notZipBinary
    case looksLikeHTML
    case looksLikeJSON

    var localizedDescription: String {
        switch self {
        case .notZipBinary:
            return NSLocalizedString(
                "下载到的文件不是有效的 zip 插件包。常见原因：下载链接过期或错误、需要登录后才能下载、或服务器返回了错误页。请在浏览器中打开该下载链接确认能直接下载 zip。",
                comment: "Plugin store install: not zip"
            )
        case .looksLikeHTML:
            return NSLocalizedString(
                "下载到的内容像是网页（HTML）而不是 zip，通常是链接失效、需要登录或权限不足。请检查商店中的插件下载地址是否仍为公开可访问的 HTTPS 直链。",
                comment: "Plugin store install: html not zip"
            )
        case .looksLikeJSON:
            return NSLocalizedString(
                "下载到的内容像是 JSON 而不是 zip，多为 API 错误响应。请检查插件包下载 URL 是否指向文件直链（例如 Supabase Storage 的公开对象 URL）。",
                comment: "Plugin store install: json not zip"
            )
        }
    }
}

/// Handles the plugin store "Install in DECK" deep link.
final class PluginStoreDeepLinkInstaller {
    static let shared = PluginStoreDeepLinkInstaller()

    private let maxZipBytes = 8 * 1024 * 1024

    private static let downloadSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config)
    }()

    private init() {}

    /// If `url` is `deck://install-plugin?...`, handles it asynchronously and returns `true`.
    func handleIfNeeded(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "deck",
              url.host == "install-plugin" else {
            return false
        }
        Task { await process(url: url) }
        return true
    }

    // MARK: - Pipeline

    private func process(url: URL) async {
        do {
            try await installFromDeckURL(url)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            await MainActor.run {
                Self.presentAlert(
                    title: NSLocalizedString("无法安装插件", comment: "Plugin store install: failure title"),
                    message: message,
                    style: .warning
                )
            }
            await log.warn("Plugin store install failed: \(message)")
        }
    }

    private func installFromDeckURL(_ url: URL) async throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw PluginStoreInstallError.missingQueryParameters
        }
        let items = components.queryItems ?? []
        guard let rawId = items.first(where: { $0.name == "id" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawId.isEmpty,
              let rawUrlString = items.first(where: { $0.name == "url" })?.value,
              !rawUrlString.isEmpty else {
            throw PluginStoreInstallError.missingQueryParameters
        }

        let pluginId: String
        do {
            pluginId = try AIPluginGeneratorService.shared.validateExternalPluginIdentifier(rawId)
        } catch {
            throw PluginStoreInstallError.invalidPluginId
        }

        guard let downloadURL = URL(string: rawUrlString) else {
            throw PluginStoreInstallError.invalidDownloadURL
        }
        guard downloadURL.scheme?.lowercased() == "https",
              downloadURL.host != nil else {
            throw PluginStoreInstallError.requiresHTTPS
        }

        // Any page can open such a link. A plugin that is not from the store is fetched only when the person agrees.
        if !PluginStoreSource.isStore(downloadURL) {
            let source = downloadURL.host ?? rawUrlString
            let agreed = await MainActor.run {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = String(
                    format: NSLocalizedString("要安装插件「%@」吗？", comment: "Plugin install link from outside the store: title, with the plugin's identifier"),
                    pluginId
                )
                alert.informativeText = String(
                    format: NSLocalizedString("此插件来自 %@，不在 Deck 插件商店中。请仅安装来源可信的插件。", comment: "Plugin install link from outside the store: message, with the host it comes from"),
                    source
                )
                alert.addButton(withTitle: NSLocalizedString("安装", comment: "Plugin install link from outside the store: confirm"))
                alert.addButton(withTitle: NSLocalizedString("取消", comment: "Common: Cancel"))
                return alert.runModal() == .alertFirstButtonReturn
            }
            guard agreed else { return }
        }

        let zipURL = try await downloadZip(from: downloadURL)
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let workRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("deck-plugin-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workRoot) }

        let extractDir = workRoot.appendingPathComponent("extract", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        do {
            try LANFileArchiver.extractArchive(at: zipURL, to: extractDir)
        } catch {
            throw PluginStoreInstallError.zipCorruptedOrTruncated
        }

        let pluginRoot = try resolvePluginRoot(afterExtractionAt: extractDir)

        let scriptsRoot = URL(fileURLWithPath: ScriptPluginService.shared.scriptsPath, isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsRoot, withIntermediateDirectories: true)

        let stagingDirectory = scriptsRoot.appendingPathComponent(
            ".\(pluginId).install-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: false)
        var shouldCleanupStaging = true
        defer {
            if shouldCleanupStaging {
                try? FileManager.default.removeItem(at: stagingDirectory)
            }
        }

        try copyPluginContents(from: pluginRoot, to: stagingDirectory)

        do {
            try AIPluginGeneratorService.shared.validateScriptPluginDirectory(at: stagingDirectory)
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            throw PluginStoreInstallError.installFailed(reason)
        }

        let pluginDirectory = scriptsRoot.appendingPathComponent(pluginId, isDirectory: true)
        let exists = FileManager.default.fileExists(atPath: pluginDirectory.path)

        if exists {
            let shouldReplace = await MainActor.run {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = NSLocalizedString("覆盖插件？", comment: "Plugin store install: overwrite title")
                alert.informativeText = String(
                    format: NSLocalizedString("已存在名为「%@」的脚本插件，是否覆盖安装？", comment: "Plugin store install: overwrite message"),
                    pluginId
                )
                alert.addButton(withTitle: NSLocalizedString("覆盖", comment: "Plugin store install: overwrite confirm"))
                alert.addButton(withTitle: NSLocalizedString("取消", comment: "Common: Cancel"))
                return alert.runModal() == .alertFirstButtonReturn
            }
            guard shouldReplace else { return }
        }

        let displayName = Self.readPluginDisplayName(at: stagingDirectory) ?? pluginId

        try moveStagingToInstalled(
            stagingDirectory: stagingDirectory,
            pluginDirectory: pluginDirectory,
            scriptsRoot: scriptsRoot,
            overwrite: exists,
            shouldCleanupStaging: &shouldCleanupStaging
        )

        await MainActor.run {
            ScriptPluginService.shared.reloadPlugins()
            Self.presentAlert(
                title: NSLocalizedString("插件已安装", comment: "Plugin store install: success title"),
                message: String(
                    format: NSLocalizedString("「%1$@」已安装到：\n%2$@", comment: "Plugin store install: success message"),
                    displayName,
                    pluginDirectory.path
                ),
                style: .informational
            )
        }
        await log.info("Plugin store install succeeded: \(pluginId) at \(pluginDirectory.path)")
    }

    private func downloadZip(from url: URL) async throws -> URL {
        var request = URLRequest(url: url)
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        request.setValue("Deck/\(appVersion) (macOS; plugin-store)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/zip, application/octet-stream, */*", forHTTPHeaderField: "Accept")

        let localURL: URL
        let response: URLResponse
        do {
            (localURL, response) = try await Self.downloadSession.download(for: request)
        } catch {
            throw PluginStoreInstallError.downloadFailed(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: localURL)
            throw PluginStoreInstallError.downloadFailed(
                NSLocalizedString("无效的响应。", comment: "Plugin store install: bad response")
            )
        }
        guard (200...299).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: localURL)
            throw PluginStoreInstallError.httpStatus(http.statusCode)
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: localURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= Int64(maxZipBytes) else {
            try? FileManager.default.removeItem(at: localURL)
            throw PluginStoreInstallError.zipEmptyOrTooLarge(limitBytes: maxZipBytes)
        }

        if let mime = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
           mime.contains("text/html") {
            try? FileManager.default.removeItem(at: localURL)
            throw PluginStoreInstallError.downloadNotValidZipArchive(.looksLikeHTML)
        }

        do {
            try Self.validateDownloadLooksLikeZip(at: localURL)
        } catch {
            try? FileManager.default.removeItem(at: localURL)
            throw error
        }

        return localURL
    }

    /// Checks the file header before extraction so HTML/JSON error pages are not treated as zips, and a clear error is reported.
    private static func validateDownloadLooksLikeZip(at fileURL: URL) throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: 1024) ?? Data()
        guard prefix.count >= 4 else {
            throw PluginStoreInstallError.downloadNotValidZipArchive(.notZipBinary)
        }

        let b0 = prefix[0], b1 = prefix[1]
        if b0 == 0x50, b1 == 0x4B {
            let b2 = prefix[2], b3 = prefix[3]
            let validSignature =
                (b2 == 0x03 && b3 == 0x04)
                || (b2 == 0x05 && b3 == 0x06)
                || (b2 == 0x07 && b3 == 0x08)
                || (b2 == 0x06 && b3 == 0x07)
                || (b2 == 0x01 && b3 == 0x02)
            if validSignature {
                return
            }
        }

        if let text = String(data: prefix, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            if lower.hasPrefix("<!doctype") || lower.hasPrefix("<html") || lower.hasPrefix("<?xml") {
                throw PluginStoreInstallError.downloadNotValidZipArchive(.looksLikeHTML)
            }
            if lower.hasPrefix("<") {
                if lower.contains("<html") || lower.contains("<head") || lower.contains("<body") {
                    throw PluginStoreInstallError.downloadNotValidZipArchive(.looksLikeHTML)
                }
            }
            if lower.hasPrefix("{") || lower.hasPrefix("[") {
                throw PluginStoreInstallError.downloadNotValidZipArchive(.looksLikeJSON)
            }
        }

        throw PluginStoreInstallError.downloadNotValidZipArchive(.notZipBinary)
    }

    // MARK: - Layout

    private func resolvePluginRoot(afterExtractionAt extractRoot: URL) throws -> URL {
        let fm = FileManager.default
        let manifestAtRoot = extractRoot.appendingPathComponent("manifest.json")
        if fm.fileExists(atPath: manifestAtRoot.path) {
            return extractRoot.standardizedFileURL
        }

        let children = try visibleChildren(at: extractRoot)
        guard children.count == 1 else {
            throw PluginStoreInstallError.invalidZipStructure
        }

        let only = children[0]
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: only.path, isDirectory: &isDir), isDir.boolValue else {
            throw PluginStoreInstallError.invalidZipStructure
        }

        let innerManifest = only.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: innerManifest.path) else {
            throw PluginStoreInstallError.invalidZipStructure
        }
        return only.standardizedFileURL
    }

    private func visibleChildren(at directory: URL) throws -> [URL] {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return items.filter { u in
            let n = u.lastPathComponent
            return n != ".DS_Store" && n != "__MACOSX"
        }
    }

    private func copyPluginContents(from source: URL, to dest: URL) throws {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        for item in items {
            let name = item.lastPathComponent
            if name == ".DS_Store" || name == "__MACOSX" { continue }
            let dst = dest.appendingPathComponent(name)
            if fm.fileExists(atPath: dst.path) {
                try fm.removeItem(at: dst)
            }
            try fm.copyItem(at: item, to: dst)
        }
    }

    private func moveStagingToInstalled(
        stagingDirectory: URL,
        pluginDirectory: URL,
        scriptsRoot: URL,
        overwrite: Bool,
        shouldCleanupStaging: inout Bool
    ) throws {
        let fm = FileManager.default
        if overwrite {
            let backupDirectory = scriptsRoot.appendingPathComponent(
                ".\(pluginDirectory.lastPathComponent).backup-\(UUID().uuidString)",
                isDirectory: true
            )
            do {
                try fm.moveItem(at: pluginDirectory, to: backupDirectory)
            } catch {
                throw PluginStoreInstallError.installFailed(
                    String(format: NSLocalizedString("备份旧插件失败：%@", comment: "Plugin store install: backup failed"), pluginDirectory.path)
                )
            }

            do {
                try fm.moveItem(at: stagingDirectory, to: pluginDirectory)
                shouldCleanupStaging = false
                try? fm.removeItem(at: backupDirectory)
            } catch {
                if fm.fileExists(atPath: pluginDirectory.path) {
                    try? fm.removeItem(at: pluginDirectory)
                }
                if (try? fm.moveItem(at: backupDirectory, to: pluginDirectory)) != nil {
                    throw PluginStoreInstallError.installFailed(
                        NSLocalizedString("替换插件失败，已自动回滚旧版本。", comment: "Plugin store install: rollback ok")
                    )
                }
                throw PluginStoreInstallError.installFailed(
                    String(format: NSLocalizedString("替换插件失败且回滚失败，备份目录：%@", comment: "Plugin store install: rollback failed"), backupDirectory.path)
                )
            }
        } else {
            do {
                try fm.moveItem(at: stagingDirectory, to: pluginDirectory)
                shouldCleanupStaging = false
            } catch {
                throw PluginStoreInstallError.installFailed(
                    String(format: NSLocalizedString("移动插件目录失败：%@", comment: "Plugin store install: move failed"), pluginDirectory.path)
                )
            }
        }
    }

    private static func readPluginDisplayName(at directory: URL) -> String? {
        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(ScriptManifest.self, from: data) else {
            return nil
        }
        let name = manifest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    @MainActor
    private static func presentAlert(title: String, message: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: NSLocalizedString("确定", comment: "Common: OK"))
        alert.runModal()
    }
}
