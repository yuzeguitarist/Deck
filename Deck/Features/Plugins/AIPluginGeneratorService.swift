// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Validate and install AI-generated JavaScript script plugins.

import Foundation

final class AIPluginGeneratorService {
    static let shared = AIPluginGeneratorService()

    let maxManifestBytes = 64 * 1024
    let maxScriptBytes = 1 * 1024 * 1024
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
                throw AIPluginGeneratorError.failedToInstallPlugin("the old plugin could not be backed up: \(pluginDirectory.path)")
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
                    throw AIPluginGeneratorError.failedToInstallPlugin("the plugin could not be replaced; the old version is back in place")
                }
                throw AIPluginGeneratorError.failedToInstallPlugin(
                    "the plugin could not be replaced; its old version is in \(backupDirectory.path)"
                )
            }
        } else {
            do {
                try fileManager.moveItem(at: stagingDirectory, to: pluginDirectory)
                shouldCleanupStaging = false
            } catch {
                throw AIPluginGeneratorError.failedToInstallPlugin("the plugin folder could not be moved: \(pluginDirectory.path)")
            }
        }

        // Unconditionally revoke any prior network grant on install/overwrite so modified code
        // requires fresh explicit authorization (D03 / CLI-04).
        ScriptPluginService.shared.revokeNetworkPermission(for: draft.pluginId)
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
            throw AIPluginGeneratorError.patchValidationFailed("manifest.json is not UTF-8 text")
        }
        guard let manifest = try? JSONDecoder().decode(ScriptManifest.self, from: manifestData) else {
            throw AIPluginGeneratorError.patchValidationFailed("manifest.json has the wrong structure")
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
        // Unconditionally revoke any prior network grant on install/overwrite so modified code
        // requires fresh explicit authorization (D03 / CLI-04).
        ScriptPluginService.shared.revokeNetworkPermission(for: draft.pluginId)
        ScriptPluginService.shared.reloadPlugins()

        return AIPluginDeleteResult(
            pluginId: draft.pluginId,
            pluginName: draft.pluginName,
            pluginPath: pluginDirectory.path
        )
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

    func pluginDisplayName(at pluginDirectory: URL, fallback: String) -> String {
        let manifestURL = pluginDirectory.appendingPathComponent("manifest.json", isDirectory: false)
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(ScriptManifest.self, from: data) else {
            return fallback
        }
        let name = manifest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? fallback : name
    }

    func appendUnique(_ value: String, to array: inout [String]) {
        if !array.contains(value) {
            array.append(value)
        }
    }

    func normalizeNewlines(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private func normalizedText(_ text: String?, fallback: String) -> String {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? fallback : trimmed
    }

    func relativePath(of fileURL: URL, from rootURL: URL) -> String {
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

    func value(afterPrefix prefix: String, in line: String) -> String? {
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

    func resolvedPluginDirectory(pluginId: String, scriptsRoot: URL) throws -> URL {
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
