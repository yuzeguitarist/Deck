// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIPluginGeneratorService {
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
            // Patched script code must be explicitly re-authorized before using the network (D03 / CLI-04).
            ScriptPluginService.shared.revokeNetworkPermission(for: draft.pluginId)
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
            throw AIPluginGeneratorError.invalidPatchFormat("the first line must be *** Begin Patch")
        }
        guard lastLine == "*** End Patch" else {
            throw AIPluginGeneratorError.invalidPatchFormat("the last line must be *** End Patch")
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
                    throw AIPluginGeneratorError.invalidPatchFormat("Update File has no path")
                }
                index += 1

                if index < endIndex,
                   lines[index].trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("*** Move to: ") {
                    throw AIPluginGeneratorError.invalidPatchFormat("*** Move to is not supported")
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
                        throw AIPluginGeneratorError.invalidPatchFormat("Update File \(path) has no @@ line before its changes")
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
                            throw AIPluginGeneratorError.invalidPatchFormat("Update File \(path) has an empty line; unchanged empty lines begin with a space")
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
                                "every changed line of Update File \(path) must begin with a space, + or -"
                            )
                        }

                        parsedAnyLine = true
                        index += 1
                    }

                    guard parsedAnyLine else {
                        throw AIPluginGeneratorError.invalidPatchFormat("a hunk of Update File \(path) is empty")
                    }
                    hunks.append(AIPluginPatchHunk(oldLines: oldLines, newLines: newLines))
                }

                guard !hunks.isEmpty else {
                    throw AIPluginGeneratorError.invalidPatchFormat("Update File \(path) changes nothing")
                }
                operations.append(.update(path: path, hunks: hunks))
                continue
            }

            if let rawPath = value(afterPrefix: "*** Add File: ", in: trimmed) {
                let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty else {
                    throw AIPluginGeneratorError.invalidPatchFormat("Add File has no path")
                }
                index += 1

                var contentLines: [String] = []
                while index < endIndex {
                    let current = lines[index]
                    if current.hasPrefix("*** ") {
                        break
                    }
                    guard current.hasPrefix("+") else {
                        throw AIPluginGeneratorError.invalidPatchFormat("every line of Add File \(path) must begin with +")
                    }
                    contentLines.append(String(current.dropFirst()))
                    index += 1
                }

                guard !contentLines.isEmpty else {
                    throw AIPluginGeneratorError.invalidPatchFormat("Add File \(path) is empty")
                }
                operations.append(.add(path: path, content: contentLines.joined(separator: "\n") + "\n"))
                continue
            }

            if let rawPath = value(afterPrefix: "*** Delete File: ", in: trimmed) {
                let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty else {
                    throw AIPluginGeneratorError.invalidPatchFormat("Delete File has no path")
                }
                operations.append(.delete(path: path))
                index += 1
                continue
            }

            throw AIPluginGeneratorError.invalidPatchFormat("unknown part of the patch: \(trimmed)")
        }

        guard !operations.isEmpty else {
            throw AIPluginGeneratorError.invalidPatchFormat("the patch is empty")
        }
        return operations
    }

    func resolvedPluginFileURL(relativePath: String, pluginDirectory: URL) throws -> URL {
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

    func validatePatchedPlugin(at pluginDirectory: URL) throws {
        try validateScriptPluginDirectory(at: pluginDirectory)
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
}
