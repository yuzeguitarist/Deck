// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Validate and install AI-generated JavaScript script plugins.

import Foundation

struct AIPluginInstallDraft: Sendable {
    let pluginId: String
    let pluginName: String
    let manifestData: Data
    let manifestMain: String
    let scriptCode: String
    let requiresNetwork: Bool
    let overwrite: Bool
}

struct AIPluginInstallResult: Sendable {
    let pluginId: String
    let pluginName: String
    let pluginPath: String
    let requiresNetwork: Bool
    let overwritten: Bool
}

struct AIPluginPatchHunk: Sendable {
    let oldLines: [String]
    let newLines: [String]
}

enum AIPluginPatchOperation: Sendable {
    case update(path: String, hunks: [AIPluginPatchHunk])
    case add(path: String, content: String)
    case delete(path: String)

    var relativePath: String {
        switch self {
        case .update(let path, _):
            return path
        case .add(let path, _):
            return path
        case .delete(let path):
            return path
        }
    }
}

struct AIPluginPatchDraft: Sendable {
    let pluginId: String
    let pluginName: String
    let pluginPath: String
    let patch: String
    let operations: [AIPluginPatchOperation]

    var touchedFiles: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for operation in operations {
            let path = operation.relativePath
            if seen.insert(path).inserted {
                ordered.append(path)
            }
        }
        return ordered
    }
}

struct AIPluginPatchResult: Sendable {
    let pluginId: String
    let pluginName: String
    let pluginPath: String
    let modifiedFiles: [String]
    let addedFiles: [String]
    let deletedFiles: [String]
}

private struct AIPluginAppliedPatchSummary: Sendable {
    let modifiedFiles: [String]
    let addedFiles: [String]
    let deletedFiles: [String]
}

struct AIPluginDeleteDraft: Sendable {
    let pluginId: String
    let pluginName: String
    let pluginPath: String
}

struct AIPluginDeleteResult: Sendable {
    let pluginId: String
    let pluginName: String
    let pluginPath: String
}

struct AIScriptPluginMetadata: Sendable {
    let pluginId: String
    let pluginName: String
    let description: String
    let version: String
    let mainFile: String
    let requiresNetwork: Bool
    let pluginPath: String
}

struct AIScriptPluginFileDetail: Sendable {
    let path: String
    let content: String
    let truncated: Bool
}

struct AIScriptPluginDetail: Sendable {
    let pluginId: String
    let pluginName: String
    let pluginPath: String
    let manifestJSON: String
    let files: [AIScriptPluginFileDetail]
}

enum AIPluginGeneratorError: LocalizedError {
    case missingManifest
    case invalidManifest
    case missingScriptCode
    case missingPluginName
    case invalidPluginId
    case invalidMainFile
    case missingPatch
    case missingPatchPluginId
    case missingReadPluginId
    case missingDeletePluginId
    case pluginNotFound(String)
    case invalidPatchFormat(String)
    case invalidPatchPath(String)
    case patchTargetNotFound(String)
    case patchTargetAlreadyExists(String)
    case patchHunkNotFound(String)
    case patchWouldEscapePluginDirectory(String)
    case scriptTooLarge(limitBytes: Int)
    case manifestTooLarge(limitBytes: Int)
    case missingTransformFunction
    case pluginAlreadyExists(String)
    case failedToCreateDirectory(String)
    case failedToWriteManifest
    case failedToWriteScript
    case failedToWriteFile(String)
    case failedToDeleteFile(String)
    case failedToDeletePlugin(String)
    case failedToReadFile(String)
    case failedToEnumeratePluginFiles(String)
    case failedToInstallPlugin(String)
    case patchValidationFailed(String)
    case pluginDiagnosticsFailed(ScriptPluginDiagnosticReport)

    var errorDescription: String? {
        switch self {
        case .missingManifest:
            return NSLocalizedString("manifest_json 不能为空", comment: "AI plugin generator error: manifest missing")
        case .invalidManifest:
            return NSLocalizedString("manifest_json 不是合法 JSON", comment: "AI plugin generator error: manifest invalid JSON")
        case .missingScriptCode:
            return NSLocalizedString("script_code 不能为空", comment: "AI plugin generator error: script code missing")
        case .missingPluginName:
            return NSLocalizedString("插件名称不能为空", comment: "AI plugin generator error: plugin name missing")
        case .invalidPluginId:
            return NSLocalizedString("plugin_id 无效，需使用字母/数字/短横线/下划线/点号，且不能以符号开头或结尾", comment: "AI plugin generator error: invalid plugin id")
        case .invalidMainFile:
            return NSLocalizedString("manifest.main 无效，仅支持当前插件目录下的文件名", comment: "AI plugin generator error: invalid manifest.main file")
        case .missingPatch:
            return NSLocalizedString("patch 不能为空", comment: "AI plugin generator error: patch missing")
        case .missingPatchPluginId:
            return NSLocalizedString("修改插件时 plugin_id 不能为空", comment: "AI plugin generator error: patch plugin id missing")
        case .missingReadPluginId:
            return NSLocalizedString("读取插件时 plugin_id 不能为空", comment: "AI plugin generator error: read plugin id missing")
        case .missingDeletePluginId:
            return NSLocalizedString("删除插件时 plugin_id 不能为空", comment: "AI plugin generator error: delete plugin id missing")
        case .pluginNotFound(let pluginId):
            return String(format: NSLocalizedString("插件 %@ 不存在，请先确认插件 ID", comment: "AI plugin generator error: plugin not found"), pluginId)
        case .invalidPatchFormat(let reason):
            return String(format: NSLocalizedString("patch 格式无效：%@", comment: "AI plugin generator error: invalid patch format"), reason)
        case .invalidPatchPath(let path):
            return String(format: NSLocalizedString("patch 文件路径无效：%@", comment: "AI plugin generator error: invalid patch path"), path)
        case .patchTargetNotFound(let path):
            return String(format: NSLocalizedString("patch 目标文件不存在：%@", comment: "AI plugin generator error: patch target missing"), path)
        case .patchTargetAlreadyExists(let path):
            return String(format: NSLocalizedString("patch 要新增的文件已存在：%@", comment: "AI plugin generator error: patch target already exists"), path)
        case .patchHunkNotFound(let path):
            return String(format: NSLocalizedString("patch 无法命中原内容：%@", comment: "AI plugin generator error: patch hunk not found"), path)
        case .patchWouldEscapePluginDirectory(let path):
            return String(format: NSLocalizedString("patch 路径越界（禁止访问插件目录外）：%@", comment: "AI plugin generator error: patch path escapes plugin directory"), path)
        case .scriptTooLarge(let limitBytes):
            return String(format: NSLocalizedString("脚本内容过大，超过限制（%d bytes）", comment: "AI plugin generator error: script too large"), limitBytes)
        case .manifestTooLarge(let limitBytes):
            return String(format: NSLocalizedString("manifest 过大，超过限制（%d bytes）", comment: "AI plugin generator error: manifest too large"), limitBytes)
        case .missingTransformFunction:
            return NSLocalizedString("脚本必须包含 transform(input) 函数", comment: "AI plugin generator error: missing transform function")
        case .pluginAlreadyExists(let pluginId):
            return String(format: NSLocalizedString("插件 %@ 已存在，请更换 plugin_id 或开启 overwrite", comment: "AI plugin generator error: plugin already exists"), pluginId)
        case .failedToCreateDirectory(let path):
            return String(format: NSLocalizedString("创建插件目录失败：%@", comment: "AI plugin generator error: failed to create directory"), path)
        case .failedToWriteManifest:
            return NSLocalizedString("写入 manifest.json 失败", comment: "AI plugin generator error: failed to write manifest")
        case .failedToWriteScript:
            return NSLocalizedString("写入脚本文件失败", comment: "AI plugin generator error: failed to write script")
        case .failedToWriteFile(let path):
            return String(format: NSLocalizedString("写入文件失败：%@", comment: "AI plugin generator error: failed to write file"), path)
        case .failedToDeleteFile(let path):
            return String(format: NSLocalizedString("删除文件失败：%@", comment: "AI plugin generator error: failed to delete file"), path)
        case .failedToDeletePlugin(let reason):
            return String(format: NSLocalizedString("删除插件失败：%@", comment: "AI plugin generator error: failed to delete plugin"), reason)
        case .failedToReadFile(let path):
            return String(format: NSLocalizedString("读取文件失败：%@", comment: "AI plugin generator error: failed to read file"), path)
        case .failedToEnumeratePluginFiles(let pluginId):
            return String(format: NSLocalizedString("遍历插件文件失败：%@", comment: "AI plugin generator error: failed to enumerate plugin files"), pluginId)
        case .failedToInstallPlugin(let reason):
            return String(format: NSLocalizedString("安装插件失败：%@", comment: "AI plugin generator error: failed to install plugin"), reason)
        case .patchValidationFailed(let reason):
            return String(format: NSLocalizedString("插件补丁校验失败：%@", comment: "AI plugin generator error: patch validation failed"), reason)
        case .pluginDiagnosticsFailed(let report):
            return String(format: NSLocalizedString("插件预检失败：%@", comment: "AI plugin generator error: diagnostics failed"), report.summary)
        }
    }

    var diagnosticReport: ScriptPluginDiagnosticReport? {
        if case .pluginDiagnosticsFailed(let report) = self {
            return report
        }
        return nil
    }
}

final class AIPluginGeneratorService {
    static let shared = AIPluginGeneratorService()

    private let maxManifestBytes = 64 * 1024
    private let maxScriptBytes = 1 * 1024 * 1024
    private let maxReadFileBytes = 256 * 1024
    private let maxReadFileCount = 24
    private let maxReadTotalChars = 120_000

    private init() {}

    func prepareDraft(parameters: [String: AIJSONValue]) throws -> AIPluginInstallDraft {
        let manifestJSON = parameters["manifest_json"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !manifestJSON.isEmpty else { throw AIPluginGeneratorError.missingManifest }

        let scriptCode = parameters["script_code"]?.stringValue ?? ""
        let trimmedScript = scriptCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedScript.isEmpty else { throw AIPluginGeneratorError.missingScriptCode }

        let scriptBytes = Data(trimmedScript.utf8).count
        guard scriptBytes <= maxScriptBytes else {
            throw AIPluginGeneratorError.scriptTooLarge(limitBytes: maxScriptBytes)
        }

        let manifestDataRaw = Data(manifestJSON.utf8)
        guard manifestDataRaw.count <= maxManifestBytes else {
            throw AIPluginGeneratorError.manifestTooLarge(limitBytes: maxManifestBytes)
        }

        guard let manifestObject = try? JSONSerialization.jsonObject(with: manifestDataRaw) as? [String: Any] else {
            throw AIPluginGeneratorError.invalidManifest
        }

        var normalized = manifestObject
        let overrideName = parameters["plugin_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceName = overrideName?.isEmpty == false
            ? overrideName!
            : (manifestObject["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !sourceName.isEmpty else { throw AIPluginGeneratorError.missingPluginName }

        var mainFile = (manifestObject["main"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "index.js"
        if mainFile.isEmpty {
            mainFile = "index.js"
        }
        guard isValidMainFilename(mainFile) else {
            throw AIPluginGeneratorError.invalidMainFile
        }

        let networkFromManifest = ((manifestObject["permissions"] as? [String: Any])?["network"] as? Bool) ?? false
        let requiresNetwork = boolValue(from: parameters["requires_network"]) ?? networkFromManifest
        let overwrite = boolValue(from: parameters["overwrite"]) ?? false

        normalized["name"] = sourceName
        normalized["main"] = mainFile

        var permissions = (normalized["permissions"] as? [String: Any]) ?? [:]
        permissions["network"] = requiresNetwork
        normalized["permissions"] = permissions

        if (normalized["version"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            normalized["version"] = "1.0.0"
        }

        let pluginIdInput = parameters["plugin_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? sourceName
        let pluginId = normalizedPluginId(from: pluginIdInput)
        guard isValidPluginId(pluginId) else {
            throw AIPluginGeneratorError.invalidPluginId
        }

        let normalizedData = try JSONSerialization.data(withJSONObject: normalized, options: [.prettyPrinted, .sortedKeys])
        guard normalizedData.count <= maxManifestBytes else {
            throw AIPluginGeneratorError.manifestTooLarge(limitBytes: maxManifestBytes)
        }

        return AIPluginInstallDraft(
            pluginId: pluginId,
            pluginName: sourceName,
            manifestData: normalizedData,
            manifestMain: mainFile,
            scriptCode: trimmedScript,
            requiresNetwork: requiresNetwork,
            overwrite: overwrite
        )
    }

    func preflightInstallDraft(_ draft: AIPluginInstallDraft) throws -> ScriptPluginDiagnosticReport {
        let fileManager = FileManager.default
        let stagingDirectory = try makeTemporaryPluginDirectory(prefix: ".\(draft.pluginId).preflight-")
        defer { try? fileManager.removeItem(at: stagingDirectory) }

        try writeInstallDraft(draft, to: stagingDirectory)
        return try validatedDiagnosticReport(for: stagingDirectory)
    }

    func preflightPatchDraft(_ draft: AIPluginPatchDraft) throws -> ScriptPluginDiagnosticReport {
        let fileManager = FileManager.default
        // copyItem(at:to:) requires the destination not to exist; do not createDirectory first, or the copy always fails (usually "file exists").
        let stagingDirectory = fileManager.temporaryDirectory.appendingPathComponent(
            ".\(draft.pluginId).patch-preflight-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fileManager.removeItem(at: stagingDirectory) }

        let sourceDirectory = URL(fileURLWithPath: draft.pluginPath, isDirectory: true).standardizedFileURL
        do {
            try fileManager.copyItem(at: sourceDirectory, to: stagingDirectory)
        } catch {
            throw AIPluginGeneratorError.failedToCreateDirectory(stagingDirectory.path)
        }

        _ = try applyPatchOperations(draft.operations, to: stagingDirectory, fileManager: fileManager)
        return try validatedDiagnosticReport(for: stagingDirectory)
    }

    func install(_ draft: AIPluginInstallDraft) throws -> AIPluginInstallResult {
        let fileManager = FileManager.default
        let scriptsRoot = URL(fileURLWithPath: ScriptPluginService.shared.scriptsPath, isDirectory: true)
        let pluginDirectory = try resolvedPluginDirectory(pluginId: draft.pluginId, scriptsRoot: scriptsRoot)

        let exists = fileManager.fileExists(atPath: pluginDirectory.path)
        if exists && !draft.overwrite {
            throw AIPluginGeneratorError.pluginAlreadyExists(draft.pluginId)
        }

        do {
            try fileManager.createDirectory(at: scriptsRoot, withIntermediateDirectories: true)
        } catch {
            throw AIPluginGeneratorError.failedToCreateDirectory(scriptsRoot.path)
        }

        let stagingDirectory = scriptsRoot.appendingPathComponent(
            ".\(draft.pluginId).install-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: false)
        } catch {
            throw AIPluginGeneratorError.failedToCreateDirectory(stagingDirectory.path)
        }
        var shouldCleanupStaging = true
        defer {
            if shouldCleanupStaging {
                try? fileManager.removeItem(at: stagingDirectory)
            }
        }

        try writeInstallDraft(draft, to: stagingDirectory)

        try validatePatchedPlugin(at: stagingDirectory)

        if exists && draft.overwrite {
            let backupDirectory = scriptsRoot.appendingPathComponent(
                ".\(draft.pluginId).backup-\(UUID().uuidString)",
                isDirectory: true
            )
            do {
                try fileManager.moveItem(at: pluginDirectory, to: backupDirectory)
            } catch {
                throw AIPluginGeneratorError.failedToInstallPlugin("备份旧插件失败：\(pluginDirectory.path)")
            }

            do {
                try fileManager.moveItem(at: stagingDirectory, to: pluginDirectory)
                shouldCleanupStaging = false
                try? fileManager.removeItem(at: backupDirectory)
            } catch {
                if fileManager.fileExists(atPath: pluginDirectory.path) {
                    try? fileManager.removeItem(at: pluginDirectory)
                }
                if (try? fileManager.moveItem(at: backupDirectory, to: pluginDirectory)) != nil {
                    throw AIPluginGeneratorError.failedToInstallPlugin("替换插件失败，已自动回滚旧版本")
                }
                throw AIPluginGeneratorError.failedToInstallPlugin(
                    "替换插件失败且回滚失败，备份目录：\(backupDirectory.path)"
                )
            }
        } else {
            do {
                try fileManager.moveItem(at: stagingDirectory, to: pluginDirectory)
                shouldCleanupStaging = false
            } catch {
                throw AIPluginGeneratorError.failedToInstallPlugin("移动插件目录失败：\(pluginDirectory.path)")
            }
        }

        ScriptPluginService.shared.reloadPlugins()

        return AIPluginInstallResult(
            pluginId: draft.pluginId,
            pluginName: draft.pluginName,
            pluginPath: pluginDirectory.path,
            requiresNetwork: draft.requiresNetwork,
            overwritten: exists && draft.overwrite
        )
    }

    func listPluginMetadata() -> [AIScriptPluginMetadata] {
        let fileManager = FileManager.default
        let scriptsRoot = URL(fileURLWithPath: ScriptPluginService.shared.scriptsPath, isDirectory: true)

        guard let entries = try? fileManager.contentsOfDirectory(
            at: scriptsRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        ) else {
            return []
        }

        var results: [AIScriptPluginMetadata] = []
        let sortedEntries = entries.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for pluginDirectory in sortedEntries {
            guard let values = try? pluginDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true,
                  values.isSymbolicLink != true else {
                continue
            }

            let pluginId = pluginDirectory.lastPathComponent
            guard isValidPluginId(pluginId) else { continue }

            let manifestURL = pluginDirectory.appendingPathComponent("manifest.json", isDirectory: false)
            guard let manifestData = try? Data(contentsOf: manifestURL),
                  manifestData.count <= maxManifestBytes,
                  let manifest = try? JSONDecoder().decode(ScriptManifest.self, from: manifestData) else {
                continue
            }

            results.append(
                AIScriptPluginMetadata(
                    pluginId: pluginId,
                    pluginName: normalizedText(manifest.name, fallback: pluginId),
                    description: normalizedText(manifest.description, fallback: ""),
                    version: normalizedText(manifest.version, fallback: ""),
                    mainFile: normalizedText(manifest.main, fallback: "index.js"),
                    requiresNetwork: manifest.permissions?.network ?? false,
                    pluginPath: pluginDirectory.path
                )
            )
        }

        return results
    }

    func readPluginDetail(pluginId: String) throws -> AIScriptPluginDetail {
        let normalizedPluginId = pluginId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedPluginId.isEmpty else {
            throw AIPluginGeneratorError.missingReadPluginId
        }
        guard isValidPluginId(normalizedPluginId) else {
            throw AIPluginGeneratorError.invalidPluginId
        }

        let fileManager = FileManager.default
        let scriptsRoot = URL(fileURLWithPath: ScriptPluginService.shared.scriptsPath, isDirectory: true)
        let pluginDirectory = try resolvedPluginDirectory(pluginId: normalizedPluginId, scriptsRoot: scriptsRoot)

        var isDirectory = ObjCBool(false)
        guard fileManager.fileExists(atPath: pluginDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw AIPluginGeneratorError.pluginNotFound(normalizedPluginId)
        }

        let manifestURL = pluginDirectory.appendingPathComponent("manifest.json", isDirectory: false)
        let manifestData: Data
        do {
            manifestData = try Data(contentsOf: manifestURL)
        } catch {
            throw AIPluginGeneratorError.failedToReadFile("manifest.json")
        }
        guard manifestData.count <= maxManifestBytes else {
            throw AIPluginGeneratorError.manifestTooLarge(limitBytes: maxManifestBytes)
        }

        guard let manifestJSON = String(data: manifestData, encoding: .utf8) else {
            throw AIPluginGeneratorError.patchValidationFailed("manifest.json 不是 UTF-8 文本")
        }
        guard let manifest = try? JSONDecoder().decode(ScriptManifest.self, from: manifestData) else {
            throw AIPluginGeneratorError.patchValidationFailed("manifest.json 不是合法格式")
        }

        guard let enumerator = fileManager.enumerator(
            at: pluginDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: .skipsHiddenFiles
        ) else {
            throw AIPluginGeneratorError.failedToEnumeratePluginFiles(normalizedPluginId)
        }

        var allFiles: [URL] = []
        for case let fileURL as URL in enumerator {
            let standardized = fileURL.standardizedFileURL
            guard let values = try? standardized.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                continue
            }
            allFiles.append(standardized)
        }

        let mainFile = normalizedText(manifest.main, fallback: "index.js")
        allFiles.sort { lhs, rhs in
            let leftPath = relativePath(of: lhs, from: pluginDirectory)
            let rightPath = relativePath(of: rhs, from: pluginDirectory)
            let leftRank = readPriority(for: leftPath, mainFile: mainFile)
            let rightRank = readPriority(for: rightPath, mainFile: mainFile)
            if leftRank != rightRank { return leftRank < rightRank }
            return leftPath < rightPath
        }

        var files: [AIScriptPluginFileDetail] = []
        var totalChars = 0

        for fileURL in allFiles {
            if files.count >= maxReadFileCount { break }
            let relativePath = relativePath(of: fileURL, from: pluginDirectory)
            if relativePath.isEmpty { continue }

            let detail: AIScriptPluginFileDetail
            if relativePath == "manifest.json" {
                detail = AIScriptPluginFileDetail(path: relativePath, content: manifestJSON, truncated: false)
            } else {
                detail = try readPluginFileDetail(
                    at: fileURL,
                    relativePath: relativePath
                )
            }

            if totalChars >= maxReadTotalChars {
                break
            }

            let remaining = maxReadTotalChars - totalChars
            if detail.content.count > remaining {
                let clipped = String(detail.content.prefix(max(remaining, 0)))
                if !clipped.isEmpty {
                    files.append(
                        AIScriptPluginFileDetail(
                            path: detail.path,
                            content: clipped + "\n\n[truncated]",
                            truncated: true
                        )
                    )
                }
                totalChars = maxReadTotalChars
                break
            }

            files.append(detail)
            totalChars += detail.content.count
        }

        return AIScriptPluginDetail(
            pluginId: normalizedPluginId,
            pluginName: normalizedText(manifest.name, fallback: normalizedPluginId),
            pluginPath: pluginDirectory.path,
            manifestJSON: manifestJSON,
            files: files
        )
    }

    func preparePatchDraft(parameters: [String: AIJSONValue]) throws -> AIPluginPatchDraft {
        let pluginId = parameters["plugin_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !pluginId.isEmpty else { throw AIPluginGeneratorError.missingPatchPluginId }
        guard isValidPluginId(pluginId) else { throw AIPluginGeneratorError.invalidPluginId }

        let rawPatch = parameters["patch"]?.stringValue ?? ""
        let patch = rawPatch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !patch.isEmpty else { throw AIPluginGeneratorError.missingPatch }

        let fileManager = FileManager.default
        let scriptsRoot = URL(fileURLWithPath: ScriptPluginService.shared.scriptsPath, isDirectory: true)
        let pluginDirectory = try resolvedPluginDirectory(pluginId: pluginId, scriptsRoot: scriptsRoot)

        var isDirectory = ObjCBool(false)
        guard fileManager.fileExists(atPath: pluginDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw AIPluginGeneratorError.pluginNotFound(pluginId)
        }

        let operations = try parsePatchOperations(from: patch)
        for operation in operations {
            _ = try resolvedPluginFileURL(
                relativePath: operation.relativePath,
                pluginDirectory: pluginDirectory
            )
        }

        return AIPluginPatchDraft(
            pluginId: pluginId,
            pluginName: pluginDisplayName(at: pluginDirectory, fallback: pluginId),
            pluginPath: pluginDirectory.path,
            patch: patch,
            operations: operations
        )
    }

    func applyPatch(_ draft: AIPluginPatchDraft) throws -> AIPluginPatchResult {
        let fileManager = FileManager.default
        let pluginDirectory = URL(fileURLWithPath: draft.pluginPath, isDirectory: true).standardizedFileURL

        var touchedURLs: [String: URL] = [:]
        var existedBefore: [String: Bool] = [:]
        var originalData: [String: Data] = [:]

        func snapshotIfNeeded(relativePath: String, url: URL) throws {
            if touchedURLs[relativePath] != nil {
                return
            }
            touchedURLs[relativePath] = url
            let exists = fileManager.fileExists(atPath: url.path)
            existedBefore[relativePath] = exists
            if exists {
                do {
                    originalData[relativePath] = try Data(contentsOf: url)
                } catch {
                    throw AIPluginGeneratorError.failedToReadFile(relativePath)
                }
            }
        }

        do {
            for operation in draft.operations {
                let path = operation.relativePath
                let fileURL = try resolvedPluginFileURL(relativePath: path, pluginDirectory: pluginDirectory)
                try snapshotIfNeeded(relativePath: path, url: fileURL)
            }

            let applied = try applyPatchOperations(draft.operations, to: pluginDirectory, fileManager: fileManager)

            try validatePatchedPlugin(at: pluginDirectory)
            ScriptPluginService.shared.reloadPlugins()

            return AIPluginPatchResult(
                pluginId: draft.pluginId,
                pluginName: draft.pluginName,
                pluginPath: pluginDirectory.path,
                modifiedFiles: applied.modifiedFiles,
                addedFiles: applied.addedFiles,
                deletedFiles: applied.deletedFiles
            )
        } catch {
            rollbackPatchedFiles(
                touchedURLs: touchedURLs,
                existedBefore: existedBefore,
                originalData: originalData,
                fileManager: fileManager
            )
            throw error
        }
    }

    func prepareDeleteDraft(parameters: [String: AIJSONValue]) throws -> AIPluginDeleteDraft {
        let pluginId = parameters["plugin_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !pluginId.isEmpty else { throw AIPluginGeneratorError.missingDeletePluginId }
        guard isValidPluginId(pluginId) else { throw AIPluginGeneratorError.invalidPluginId }

        let fileManager = FileManager.default
        let scriptsRoot = URL(fileURLWithPath: ScriptPluginService.shared.scriptsPath, isDirectory: true)
        let pluginDirectory = try resolvedPluginDirectory(pluginId: pluginId, scriptsRoot: scriptsRoot)

        var isDirectory = ObjCBool(false)
        guard fileManager.fileExists(atPath: pluginDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw AIPluginGeneratorError.pluginNotFound(pluginId)
        }

        guard let values = try? pluginDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true,
              values.isSymbolicLink != true else {
            throw AIPluginGeneratorError.pluginNotFound(pluginId)
        }

        return AIPluginDeleteDraft(
            pluginId: pluginId,
            pluginName: pluginDisplayName(at: pluginDirectory, fallback: pluginId),
            pluginPath: pluginDirectory.path
        )
    }

    func deletePlugin(_ draft: AIPluginDeleteDraft) throws -> AIPluginDeleteResult {
        let fileManager = FileManager.default
        let pluginDirectory = URL(fileURLWithPath: draft.pluginPath, isDirectory: true).standardizedFileURL

        var isDirectory = ObjCBool(false)
        guard fileManager.fileExists(atPath: pluginDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw AIPluginGeneratorError.pluginNotFound(draft.pluginId)
        }

        do {
            try fileManager.removeItem(at: pluginDirectory)
        } catch {
            throw AIPluginGeneratorError.failedToDeletePlugin(pluginDirectory.path)
        }

        ScriptPluginService.shared.revokeNetworkPermission(for: draft.pluginId)
        ScriptPluginService.shared.reloadPlugins()

        return AIPluginDeleteResult(
            pluginId: draft.pluginId,
            pluginName: draft.pluginName,
            pluginPath: pluginDirectory.path
        )
    }

    private func parsePatchOperations(from patch: String) throws -> [AIPluginPatchOperation] {
        var lines = normalizeNewlines(patch).components(separatedBy: "\n")
        if lines.count >= 4 {
            let first = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let last = lines.last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if (first == "<<EOF" || first == "<<'EOF'" || first == "<<\"EOF\""),
               last == "EOF" {
                lines.removeFirst()
                lines.removeLast()
            }
        }

        let firstLine = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lastLine = lines.last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard firstLine == "*** Begin Patch" else {
            throw AIPluginGeneratorError.invalidPatchFormat("首行必须是 *** Begin Patch")
        }
        guard lastLine == "*** End Patch" else {
            throw AIPluginGeneratorError.invalidPatchFormat("末行必须是 *** End Patch")
        }

        var operations: [AIPluginPatchOperation] = []
        var index = 1
        let endIndex = lines.count - 1

        while index < endIndex {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                index += 1
                continue
            }

            if let rawPath = value(afterPrefix: "*** Update File: ", in: trimmed) {
                let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty else {
                    throw AIPluginGeneratorError.invalidPatchFormat("Update File 缺少路径")
                }
                index += 1

                if index < endIndex,
                   lines[index].trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("*** Move to: ") {
                    throw AIPluginGeneratorError.invalidPatchFormat("暂不支持 *** Move to")
                }

                var hunks: [AIPluginPatchHunk] = []
                while index < endIndex {
                    let current = lines[index]
                    let currentTrimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if currentTrimmed.hasPrefix("*** ") {
                        break
                    }
                    if currentTrimmed.isEmpty {
                        index += 1
                        continue
                    }

                    let hasContextMarker = currentTrimmed == "@@" || currentTrimmed.hasPrefix("@@ ")
                    if hasContextMarker {
                        index += 1
                    } else if !hunks.isEmpty {
                        throw AIPluginGeneratorError.invalidPatchFormat("Update File \(path) 缺少 @@ 区块头")
                    }

                    var oldLines: [String] = []
                    var newLines: [String] = []
                    var parsedAnyLine = false

                    while index < endIndex {
                        let diffLine = lines[index]
                        let diffTrimmed = diffLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        if diffTrimmed == "*** End of File" {
                            index += 1
                            break
                        }
                        if diffLine.hasPrefix("*** ") || diffLine == "@@" || diffLine.hasPrefix("@@ ") {
                            break
                        }
                        if diffLine == "\\ No newline at end of file" {
                            index += 1
                            continue
                        }

                        if diffLine.isEmpty {
                            oldLines.append("")
                            newLines.append("")
                            parsedAnyLine = true
                            index += 1
                            continue
                        }

                        guard let marker = diffLine.first else {
                            throw AIPluginGeneratorError.invalidPatchFormat("Update File \(path) 存在空白差异行")
                        }
                        let payload = String(diffLine.dropFirst())

                        switch marker {
                        case " ":
                            oldLines.append(payload)
                            newLines.append(payload)
                        case "+":
                            newLines.append(payload)
                        case "-":
                            oldLines.append(payload)
                        default:
                            throw AIPluginGeneratorError.invalidPatchFormat(
                                "Update File \(path) 的差异行必须以空格/+/-开头"
                            )
                        }

                        parsedAnyLine = true
                        index += 1
                    }

                    guard parsedAnyLine else {
                        throw AIPluginGeneratorError.invalidPatchFormat("Update File \(path) 的 hunk 为空")
                    }
                    hunks.append(AIPluginPatchHunk(oldLines: oldLines, newLines: newLines))
                }

                guard !hunks.isEmpty else {
                    throw AIPluginGeneratorError.invalidPatchFormat("Update File \(path) 缺少任何变更")
                }
                operations.append(.update(path: path, hunks: hunks))
                continue
            }

            if let rawPath = value(afterPrefix: "*** Add File: ", in: trimmed) {
                let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty else {
                    throw AIPluginGeneratorError.invalidPatchFormat("Add File 缺少路径")
                }
                index += 1

                var contentLines: [String] = []
                while index < endIndex {
                    let current = lines[index]
                    if current.hasPrefix("*** ") {
                        break
                    }
                    guard current.hasPrefix("+") else {
                        throw AIPluginGeneratorError.invalidPatchFormat("Add File \(path) 的每行都必须以 + 开头")
                    }
                    contentLines.append(String(current.dropFirst()))
                    index += 1
                }

                guard !contentLines.isEmpty else {
                    throw AIPluginGeneratorError.invalidPatchFormat("Add File \(path) 不能为空")
                }
                operations.append(.add(path: path, content: contentLines.joined(separator: "\n") + "\n"))
                continue
            }

            if let rawPath = value(afterPrefix: "*** Delete File: ", in: trimmed) {
                let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty else {
                    throw AIPluginGeneratorError.invalidPatchFormat("Delete File 缺少路径")
                }
                operations.append(.delete(path: path))
                index += 1
                continue
            }

            throw AIPluginGeneratorError.invalidPatchFormat("未知补丁段落：\(trimmed)")
        }

        guard !operations.isEmpty else {
            throw AIPluginGeneratorError.invalidPatchFormat("补丁为空")
        }
        return operations
    }

    private func resolvedPluginFileURL(relativePath: String, pluginDirectory: URL) throws -> URL {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AIPluginGeneratorError.invalidPatchPath(relativePath)
        }
        guard !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("~"),
              !trimmed.contains("\\") else {
            throw AIPluginGeneratorError.invalidPatchPath(relativePath)
        }

        let root = pluginDirectory.standardizedFileURL
        let candidate = root.appendingPathComponent(trimmed, isDirectory: false).standardizedFileURL
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"

        guard candidate.path.hasPrefix(rootPath) else {
            throw AIPluginGeneratorError.patchWouldEscapePluginDirectory(relativePath)
        }
        guard candidate.path != root.path else {
            throw AIPluginGeneratorError.invalidPatchPath(relativePath)
        }
        return candidate
    }

    private func applyUpdateHunks(
        _ hunks: [AIPluginPatchHunk],
        to original: String,
        relativePath: String
    ) throws -> String {
        var output = normalizeNewlines(original)
        let hadTrailingNewline = output.hasSuffix("\n")
        var searchStart = output.startIndex

        for hunk in hunks {
            let oldBlock = hunk.oldLines.joined(separator: "\n")
            let newBlock = hunk.newLines.joined(separator: "\n")

            if oldBlock.isEmpty {
                if output.isEmpty {
                    output = newBlock
                } else if newBlock.isEmpty {
                    // no-op
                } else if output.hasSuffix("\n") {
                    output += newBlock
                } else {
                    output += "\n" + newBlock
                }
                searchStart = output.endIndex
                continue
            }

            if let range = findMatchRange(of: oldBlock, in: output, from: searchStart) {
                output.replaceSubrange(range, with: newBlock)
                searchStart = output.index(
                    range.lowerBound,
                    offsetBy: newBlock.count,
                    limitedBy: output.endIndex
                ) ?? output.endIndex
                continue
            }

            let oldWithEnding = oldBlock + "\n"
            if let range = findMatchRange(of: oldWithEnding, in: output, from: searchStart) {
                let replacement = newBlock.isEmpty ? "" : (newBlock + "\n")
                output.replaceSubrange(range, with: replacement)
                searchStart = output.index(
                    range.lowerBound,
                    offsetBy: replacement.count,
                    limitedBy: output.endIndex
                ) ?? output.endIndex
                continue
            }

            throw AIPluginGeneratorError.patchHunkNotFound(relativePath)
        }

        if hadTrailingNewline, !output.isEmpty, !output.hasSuffix("\n") {
            output += "\n"
        }
        return output
    }

    private func findMatchRange(
        of needle: String,
        in haystack: String,
        from start: String.Index
    ) -> Range<String.Index>? {
        if let range = haystack.range(of: needle, range: start..<haystack.endIndex) {
            return range
        }
        return haystack.range(of: needle)
    }

    private func makeTemporaryPluginDirectory(prefix: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            prefix + UUID().uuidString,
            isDirectory: true
        )
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        } catch {
            throw AIPluginGeneratorError.failedToCreateDirectory(directory.path)
        }
        return directory
    }

    private func writeInstallDraft(_ draft: AIPluginInstallDraft, to directory: URL) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw AIPluginGeneratorError.failedToCreateDirectory(directory.path)
        }

        let manifestURL = directory.appendingPathComponent("manifest.json", isDirectory: false)
        do {
            try draft.manifestData.write(to: manifestURL, options: .atomic)
        } catch {
            throw AIPluginGeneratorError.failedToWriteManifest
        }

        let scriptURL = directory.appendingPathComponent(draft.manifestMain, isDirectory: false)
        do {
            try draft.scriptCode.write(to: scriptURL, atomically: true, encoding: .utf8)
        } catch {
            throw AIPluginGeneratorError.failedToWriteScript
        }
    }

    private func validatedDiagnosticReport(for pluginDirectory: URL) throws -> ScriptPluginDiagnosticReport {
        try validateAllPluginFilesInTree(at: pluginDirectory)
        let report = ScriptPluginDiagnosticsService.shared.analyzePluginDirectory(at: pluginDirectory)
        if report.hasBlockingIssues {
            throw AIPluginGeneratorError.pluginDiagnosticsFailed(report)
        }
        return report
    }

    private func applyPatchOperations(
        _ operations: [AIPluginPatchOperation],
        to pluginDirectory: URL,
        fileManager: FileManager
    ) throws -> AIPluginAppliedPatchSummary {
        var modifiedFiles: [String] = []
        var addedFiles: [String] = []
        var deletedFiles: [String] = []

        for operation in operations {
            let path = operation.relativePath
            let fileURL = try resolvedPluginFileURL(relativePath: path, pluginDirectory: pluginDirectory)

            switch operation {
            case .update(_, let hunks):
                guard fileManager.fileExists(atPath: fileURL.path) else {
                    throw AIPluginGeneratorError.patchTargetNotFound(path)
                }
                let oldRaw: String
                do {
                    oldRaw = try String(contentsOf: fileURL, encoding: .utf8)
                } catch {
                    throw AIPluginGeneratorError.failedToReadFile(path)
                }

                let newRaw = try applyUpdateHunks(hunks, to: oldRaw, relativePath: path)
                let newData = Data(newRaw.utf8)
                try validateSizeLimit(for: newData, relativePath: path)
                do {
                    try newData.write(to: fileURL, options: .atomic)
                } catch {
                    throw AIPluginGeneratorError.failedToWriteFile(path)
                }
                appendUnique(path, to: &modifiedFiles)

            case .add(_, let content):
                guard !fileManager.fileExists(atPath: fileURL.path) else {
                    throw AIPluginGeneratorError.patchTargetAlreadyExists(path)
                }
                let newData = Data(content.utf8)
                try validateSizeLimit(for: newData, relativePath: path)
                do {
                    let parent = fileURL.deletingLastPathComponent()
                    try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
                    try newData.write(to: fileURL, options: .atomic)
                } catch {
                    throw AIPluginGeneratorError.failedToWriteFile(path)
                }
                appendUnique(path, to: &addedFiles)

            case .delete:
                guard fileManager.fileExists(atPath: fileURL.path) else {
                    throw AIPluginGeneratorError.patchTargetNotFound(path)
                }
                do {
                    try fileManager.removeItem(at: fileURL)
                } catch {
                    throw AIPluginGeneratorError.failedToDeleteFile(path)
                }
                appendUnique(path, to: &deletedFiles)
            }
        }

        return AIPluginAppliedPatchSummary(
            modifiedFiles: modifiedFiles,
            addedFiles: addedFiles,
            deletedFiles: deletedFiles
        )
    }

    /// Validates a script plugin directory (manifest, main script, transform, per-file size limits). Used by AI install and plugin-store deep-link install.
    func validateScriptPluginDirectory(at pluginDirectory: URL) throws {
        _ = try validatedDiagnosticReport(for: pluginDirectory)
    }

    private func validateManifestMainAndTransform(at pluginDirectory: URL) throws {
        let manifestURL = pluginDirectory.appendingPathComponent("manifest.json", isDirectory: false)
        let manifestData: Data
        do {
            manifestData = try Data(contentsOf: manifestURL)
        } catch {
            throw AIPluginGeneratorError.patchValidationFailed("缺少 manifest.json")
        }

        guard manifestData.count <= maxManifestBytes else {
            throw AIPluginGeneratorError.manifestTooLarge(limitBytes: maxManifestBytes)
        }

        guard let manifest = try? JSONDecoder().decode(ScriptManifest.self, from: manifestData) else {
            throw AIPluginGeneratorError.patchValidationFailed("manifest.json 不是合法格式")
        }

        guard isValidMainFilename(manifest.main) else {
            throw AIPluginGeneratorError.invalidMainFile
        }

        let mainURL = try resolvedPluginFileURL(relativePath: manifest.main, pluginDirectory: pluginDirectory)
        guard FileManager.default.fileExists(atPath: mainURL.path) else {
            throw AIPluginGeneratorError.patchValidationFailed("主脚本不存在：\(manifest.main)")
        }

        let scriptData: Data
        do {
            scriptData = try Data(contentsOf: mainURL)
        } catch {
            throw AIPluginGeneratorError.failedToReadFile(manifest.main)
        }

        guard scriptData.count <= maxScriptBytes else {
            throw AIPluginGeneratorError.scriptTooLarge(limitBytes: maxScriptBytes)
        }
        guard let scriptText = String(data: scriptData, encoding: .utf8) else {
            throw AIPluginGeneratorError.patchValidationFailed("主脚本不是 UTF-8 文本")
        }
        guard containsTransformFunction(in: scriptText) else {
            throw AIPluginGeneratorError.missingTransformFunction
        }
    }

    /// Validates that a `plugin_id` string matches the local script directory naming rules (e.g. for plugin-store deep links).
    func validateExternalPluginIdentifier(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidPluginId(trimmed) else {
            throw AIPluginGeneratorError.invalidPluginId
        }
        return trimmed
    }

    private func validateAllPluginFilesInTree(at pluginDirectory: URL) throws {
        let fm = FileManager.default
        let root = pluginDirectory.standardizedFileURL
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        ) else {
            return
        }

        for case let itemURL as URL in enumerator {
            guard let values = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
                continue
            }
            if values.isSymbolicLink == true {
                throw AIPluginGeneratorError.patchValidationFailed("插件目录内不允许使用符号链接：\(itemURL.lastPathComponent)")
            }
            guard values.isRegularFile == true else { continue }

            let rel = relativePath(of: itemURL, from: root)
            if rel == ".DS_Store" || rel.hasSuffix("/.DS_Store") { continue }

            let data: Data
            do {
                data = try Data(contentsOf: itemURL)
            } catch {
                throw AIPluginGeneratorError.failedToReadFile(rel)
            }
            try validateSizeLimit(for: data, relativePath: rel)
        }
    }

    private func validatePatchedPlugin(at pluginDirectory: URL) throws {
        try validateScriptPluginDirectory(at: pluginDirectory)
    }

    private func validateSizeLimit(for data: Data, relativePath: String) throws {
        if relativePath == "manifest.json" || relativePath.hasSuffix("/manifest.json") {
            guard data.count <= maxManifestBytes else {
                throw AIPluginGeneratorError.manifestTooLarge(limitBytes: maxManifestBytes)
            }
            return
        }
        guard data.count <= maxScriptBytes else {
            throw AIPluginGeneratorError.scriptTooLarge(limitBytes: maxScriptBytes)
        }
    }

    private func rollbackPatchedFiles(
        touchedURLs: [String: URL],
        existedBefore: [String: Bool],
        originalData: [String: Data],
        fileManager: FileManager
    ) {
        for (path, url) in touchedURLs {
            let existed = existedBefore[path] ?? false
            if existed {
                guard let data = originalData[path] else { continue }
                let parent = url.deletingLastPathComponent()
                try? fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
                try? data.write(to: url, options: .atomic)
            } else if fileManager.fileExists(atPath: url.path) {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    private func pluginDisplayName(at pluginDirectory: URL, fallback: String) -> String {
        let manifestURL = pluginDirectory.appendingPathComponent("manifest.json", isDirectory: false)
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(ScriptManifest.self, from: data) else {
            return fallback
        }
        let name = manifest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? fallback : name
    }

    private func appendUnique(_ value: String, to array: inout [String]) {
        if !array.contains(value) {
            array.append(value)
        }
    }

    private func normalizeNewlines(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private func normalizedText(_ text: String?, fallback: String) -> String {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? fallback : trimmed
    }

    private func relativePath(of fileURL: URL, from rootURL: URL) -> String {
        let rootPath = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        let fullPath = fileURL.path
        guard fullPath.hasPrefix(rootPath) else { return fileURL.lastPathComponent }
        return String(fullPath.dropFirst(rootPath.count))
    }

    private func readPriority(for relativePath: String, mainFile: String) -> Int {
        if relativePath == "manifest.json" { return 0 }
        if relativePath == mainFile { return 1 }
        return 2
    }

    private func readPluginFileDetail(at fileURL: URL, relativePath: String) throws -> AIScriptPluginFileDetail {
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        if fileSize > maxReadFileBytes {
            return AIScriptPluginFileDetail(
                path: relativePath,
                content: "[omitted: file too large (\(fileSize) bytes)]",
                truncated: true
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw AIPluginGeneratorError.failedToReadFile(relativePath)
        }

        guard let text = String(data: data, encoding: .utf8) else {
            return AIScriptPluginFileDetail(
                path: relativePath,
                content: "[omitted: binary or non-UTF8 file]",
                truncated: true
            )
        }

        if text.count > maxReadFileBytes {
            return AIScriptPluginFileDetail(
                path: relativePath,
                content: String(text.prefix(maxReadFileBytes)) + "\n\n[truncated]",
                truncated: true
            )
        }

        return AIScriptPluginFileDetail(path: relativePath, content: text, truncated: false)
    }

    private func value(afterPrefix prefix: String, in line: String) -> String? {
        guard line.hasPrefix(prefix) else { return nil }
        return String(line.dropFirst(prefix.count))
    }

    private func boolValue(from value: AIJSONValue?) -> Bool? {
        guard let value else { return nil }
        switch value {
        case .bool(let result):
            return result
        case .number(let number):
            return number != 0
        case .string(let text):
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["true", "1", "yes", "on"].contains(normalized) {
                return true
            }
            if ["false", "0", "no", "off"].contains(normalized) {
                return false
            }
            return nil
        default:
            return nil
        }
    }

    private func containsTransformFunction(in script: String) -> Bool {
        if script.range(of: #"(?m)\bfunction\s+transform\s*\("#, options: .regularExpression) != nil {
            return true
        }
        if script.range(of: #"(?m)\btransform\s*:\s*function\s*\("#, options: .regularExpression) != nil {
            return true
        }
        if script.range(of: #"(?m)\btransform\s*=\s*\("#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private func isValidMainFilename(_ value: String) -> Bool {
        if value.contains("/") || value.contains("\\") || value.contains("..") {
            return false
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func normalizedPluginId(from raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var output = ""
        output.reserveCapacity(lower.count)

        var lastWasDash = false
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                output.unicodeScalars.append(scalar)
                lastWasDash = false
                continue
            }
            if scalar == "_" || scalar == "-" || scalar == "." {
                output.unicodeScalars.append(scalar)
                lastWasDash = false
                continue
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasDash {
                    output.append("-")
                    lastWasDash = true
                }
            }
        }

        let trimmed = output.trimmingCharacters(in: CharacterSet(charactersIn: "-_."))
        if trimmed.isEmpty {
            return "script-plugin-\(Int(Date().timeIntervalSince1970))"
        }
        return String(trimmed.prefix(64))
    }

    private func isValidPluginId(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        guard value.range(of: #"^[a-z0-9](?:[a-z0-9._-]{0,62}[a-z0-9])?$"#, options: .regularExpression) != nil else {
            return false
        }
        return value != "." && value != ".."
    }

    private func resolvedPluginDirectory(pluginId: String, scriptsRoot: URL) throws -> URL {
        guard isValidPluginId(pluginId) else {
            throw AIPluginGeneratorError.invalidPluginId
        }

        let root = scriptsRoot.standardizedFileURL
        let candidate = root.appendingPathComponent(pluginId, isDirectory: true).standardizedFileURL
        let rootPath = root.path
        let childPath = candidate.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        guard childPath.hasPrefix(rootPrefix),
              candidate.lastPathComponent == pluginId else {
            throw AIPluginGeneratorError.invalidPluginId
        }

        return candidate
    }
}
