// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIPluginGeneratorService {
    func validatedDiagnosticReport(for pluginDirectory: URL) throws -> ScriptPluginDiagnosticReport {
        try validateAllPluginFilesInTree(at: pluginDirectory)
        let report = ScriptPluginDiagnosticsService.shared.analyzePluginDirectory(at: pluginDirectory)
        if report.hasBlockingIssues {
            throw AIPluginGeneratorError.pluginDiagnosticsFailed(report)
        }
        return report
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
            throw AIPluginGeneratorError.patchValidationFailed("manifest.json is missing")
        }

        guard manifestData.count <= maxManifestBytes else {
            throw AIPluginGeneratorError.manifestTooLarge(limitBytes: maxManifestBytes)
        }

        guard let manifest = try? JSONDecoder().decode(ScriptManifest.self, from: manifestData) else {
            throw AIPluginGeneratorError.patchValidationFailed("manifest.json has the wrong structure")
        }

        guard isValidMainFilename(manifest.main) else {
            throw AIPluginGeneratorError.invalidMainFile
        }

        let mainURL = try resolvedPluginFileURL(relativePath: manifest.main, pluginDirectory: pluginDirectory)
        guard FileManager.default.fileExists(atPath: mainURL.path) else {
            throw AIPluginGeneratorError.patchValidationFailed("The main script is missing: \(manifest.main)")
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
            throw AIPluginGeneratorError.patchValidationFailed("The main script is not UTF-8 text")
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
                throw AIPluginGeneratorError.patchValidationFailed("A plugin folder cannot contain symbolic links: \(itemURL.lastPathComponent)")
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

    func validateSizeLimit(for data: Data, relativePath: String) throws {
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

    func isValidMainFilename(_ value: String) -> Bool {
        if value.contains("/") || value.contains("\\") || value.contains("..") {
            return false
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func normalizedPluginId(from raw: String) -> String {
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

    func isValidPluginId(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        guard value.range(of: #"^[a-z0-9](?:[a-z0-9._-]{0,62}[a-z0-9])?$"#, options: .regularExpression) != nil else {
            return false
        }
        return value != "." && value != ".."
    }
}
