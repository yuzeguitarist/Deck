// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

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
            return "manifest_json cannot be empty"
        case .invalidManifest:
            return "manifest_json is not valid JSON"
        case .missingScriptCode:
            return "script_code cannot be empty"
        case .missingPluginName:
            return "Plugin name can't be empty"
        case .invalidPluginId:
            return "Invalid plugin_id: use only letters, digits, hyphen, underscore, and dot; it cannot start or end with a symbol"
        case .invalidMainFile:
            return "Invalid manifest.main: only file names in the current plugin folder are allowed"
        case .missingPatch:
            return "patch cannot be empty"
        case .missingPatchPluginId:
            return "plugin_id can't be empty when editing a plugin"
        case .missingReadPluginId:
            return "plugin_id can't be empty when reading a plugin"
        case .missingDeletePluginId:
            return "plugin_id cannot be empty when deleting a plugin"
        case .pluginNotFound(let pluginId):
            return String(format: "Plugin %@ doesn't exist; check the plugin ID first.", pluginId)
        case .invalidPatchFormat(let reason):
            return String(format: "Invalid patch format: %@", reason)
        case .invalidPatchPath(let path):
            return String(format: "Invalid patch file path: %@", path)
        case .patchTargetNotFound(let path):
            return String(format: "Couldn't find patch target file: %@", path)
        case .patchTargetAlreadyExists(let path):
            return String(format: "File to be added by patch already exists: %@", path)
        case .patchHunkNotFound(let path):
            return String(format: "Couldn't match patch to original content: %@", path)
        case .patchWouldEscapePluginDirectory(let path):
            return String(format: "Patch path escapes plugin directory: %@", path)
        case .scriptTooLarge(let limitBytes):
            return String(format: "Script is too large (limit: %d bytes)", limitBytes)
        case .manifestTooLarge(let limitBytes):
            return String(format: "manifest is too large (limit: %d bytes)", limitBytes)
        case .missingTransformFunction:
            return "The script must define a transform(input) function"
        case .pluginAlreadyExists(let pluginId):
            return String(format: "Plugin %@ already exists; change plugin_id or enable overwrite", pluginId)
        case .failedToCreateDirectory(let path):
            return String(format: "Couldn't create plugin folder: %@", path)
        case .failedToWriteManifest:
            return "Couldn't write manifest.json"
        case .failedToWriteScript:
            return "Couldn't write script file"
        case .failedToWriteFile(let path):
            return String(format: "Couldn't write file: %@", path)
        case .failedToDeleteFile(let path):
            return String(format: "Couldn't delete file: %@", path)
        case .failedToDeletePlugin(let reason):
            return String(format: "Couldn't delete plugin: %@", reason)
        case .failedToReadFile(let path):
            return String(format: "Couldn't read file: %@", path)
        case .failedToEnumeratePluginFiles(let pluginId):
            return String(format: "Couldn't list plugin files: %@", pluginId)
        case .failedToInstallPlugin(let reason):
            return String(format: "Couldn't install plugin: %@", reason)
        case .patchValidationFailed(let reason):
            return String(format: "Plugin patch validation failed: %@", reason)
        case .pluginDiagnosticsFailed(let report):
            return String(format: "Plugin preflight failed: %@", report.summary)
        }
    }

    var diagnosticReport: ScriptPluginDiagnosticReport? {
        if case .pluginDiagnosticsFailed(let report) = self {
            return report
        }
        return nil
    }
}
