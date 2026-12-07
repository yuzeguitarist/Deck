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
