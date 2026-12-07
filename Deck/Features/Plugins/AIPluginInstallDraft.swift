// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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

struct AIPluginAppliedPatchSummary: Sendable {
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
