// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum UpdateError: LocalizedError {
    case invalidLocalVersion(String)
    case noValidReleaseFound
    case invalidReleaseURL
    case httpError(Int)
    case invalidHdiutilOutput
    case appNotFoundInDMG
    case bundleIdMismatch(expected: String, got: String?)
    case teamIdMismatch(expected: String, got: String?)
    case missingSigningTeamIdentifier(target: String)
    case updateSignatureInvalid(OSStatus)
    case processFailed(String, UpdaterCore.ProcessResult)
    case translocatedApp
    case installScriptDidNotStart
    case invalidAssetName(String)
    case missingReleaseSHA256(String)
    case invalidReleaseSHA256(String)
    case updateHashRecordMissing
    case updateHashRecordCorrupted
    case updateHashMismatch(local: String, remote: String)
    case updateAssetSizeMismatch(local: Int64, remote: Int64)
    case updateAssetNameMismatch(expected: String, got: String)
    case updateVersionChangedRequiresConfirmation(newTag: String)
    case updateAssetChangedRequiresConfirmation(newTag: String)
    case updateRecordVersionMismatch(expected: String, got: String)
    case updateHashInfoInconsistent(latestVersion: String, detailVersion: String)
    case downloadedFileSizeMismatch(expected: Int64, got: Int64)
    case downloadedFileHashMismatch(expected: String, got: String)
    case downloadedAssetStillPropagating(tag: String)
    case missingReleaseSignature(String)
    case invalidReleaseSignature(String)
    case updateDowngradeBlocked(current: String, candidate: String)
    case stagedBundleVersionMismatch(expected: String, got: String?)
    case downloadSizeLimitExceeded(limit: Int64)
    case installDirectoryNotWritable(dmgPath: String)

    var errorDescription: String? {
        switch self {
        case .invalidLocalVersion(let raw):
            return String(
                format: NSLocalizedString("本地版本号解析失败：%@", comment: "Update error: invalid local version"),
                raw
            )
        case .noValidReleaseFound:
            return NSLocalizedString("未找到可用的 Release（缺少可解析版本号或缺少 .dmg 资源）", comment: "Update error: no valid release")
        case .invalidReleaseURL:
            return NSLocalizedString("Release URL/Download URL 无效", comment: "Update error: invalid release URL")
        case .httpError(let code):
            return String(
                format: NSLocalizedString("网络请求失败（HTTP %d）", comment: "Update error: http error"),
                code
            )
        case .invalidHdiutilOutput:
            return NSLocalizedString("DMG 挂载信息解析失败（hdiutil 输出异常）", comment: "Update error: invalid hdiutil output")
        case .appNotFoundInDMG:
            return NSLocalizedString("DMG 中未找到 .app（请检查发布的 DMG 内容）", comment: "Update error: app not found in DMG")
        case .bundleIdMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("更新包 Bundle ID 不匹配（期望 %@，实际 %@）", comment: "Update error: bundle id mismatch"),
                expected,
                got ?? "nil"
            )
        case .teamIdMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("更新包签名 Team ID 不匹配（期望 %@，实际 %@）", comment: "Update error: team id mismatch"),
                expected,
                got ?? "nil"
            )
        case .missingSigningTeamIdentifier(let target):
            return String(
                format: NSLocalizedString("%@缺少可用的签名 Team ID，已阻止更新。", comment: "Update error: missing signing team id"),
                target
            )
        case .updateSignatureInvalid:
            return NSLocalizedString("无法验证此更新的签名。请从 deckclip.app 下载最新版本。", comment: "Update error: the downloaded update has no valid Developer ID signature")
        case .processFailed(let name, let result):
            return String(
                format: NSLocalizedString("命令执行失败：%@（code=%d）\n%@", comment: "Update error: process failed"),
                name,
                result.exitCode,
                result.stderr
            )
        case .translocatedApp:
            return NSLocalizedString("当前 Deck 似乎处于 App Translocation（通常是从 DMG/下载目录直接运行）。请把 Deck.app 移到 /Applications 后再更新。", comment: "Update error: translocated app")
        case .installScriptDidNotStart:
            return NSLocalizedString("安装脚本启动失败（未检测到启动标记）。", comment: "Update error: install script did not start")
        case .invalidAssetName(let name):
            return String(
                format: NSLocalizedString("更新资源名称非法：%@", comment: "Update error: invalid asset name"),
                name
            )
        case .missingReleaseSHA256(let version):
            return String(
                format: NSLocalizedString("Release 缺少 SHA-256（版本 %@）", comment: "Update error: release missing sha256"),
                version
            )
        case .invalidReleaseSHA256(let value):
            return String(
                format: NSLocalizedString("SHA-256 格式无效：%@", comment: "Update error: invalid sha256"),
                value
            )
        case .updateHashRecordMissing:
            return NSLocalizedString("未找到本地更新校验记录，请先手动检查更新后再安装。", comment: "Update error: hash record missing")
        case .updateHashRecordCorrupted:
            return NSLocalizedString("本地更新校验记录已损坏或被篡改，请重新检查更新。", comment: "Update error: hash record corrupted")
        case .updateHashMismatch(let local, let remote):
            return String(
                format: NSLocalizedString("更新校验失败：本地 SHA-256 与服务器不一致。\n本地：%@\n服务器：%@", comment: "Update error: sha mismatch"),
                local,
                remote
            )
        case .updateAssetSizeMismatch(let local, let remote):
            return String(
                format: NSLocalizedString("更新校验失败：文件大小不一致（本地记录 %@，服务器 %@）。", comment: "Update error: size mismatch"),
                "\(local)",
                "\(remote)"
            )
        case .updateAssetNameMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("更新校验失败：资源文件名不一致（期望 %@，实际 %@）。", comment: "Update error: asset name mismatch"),
                expected,
                got
            )
        case .updateVersionChangedRequiresConfirmation(let newTag):
            return String(
                format: NSLocalizedString("检测到更新版本已变化，已切换到 %@，请再次确认后更新。", comment: "Update error: version changed"),
                newTag
            )
        case .updateAssetChangedRequiresConfirmation(let newTag):
            return String(
                format: NSLocalizedString("检测到 %@ 的安装包已刷新，请再次确认后更新。", comment: "Update error: asset changed"),
                newTag
            )
        case .updateRecordVersionMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("更新版本校验失败（记录 %@，当前 %@）。请重新检查更新。", comment: "Update error: record version mismatch"),
                expected,
                got
            )
        case .updateHashInfoInconsistent(let latestVersion, let detailVersion):
            return String(
                format: NSLocalizedString("更新接口返回不一致（hash 版本 %@，详情版本 %@）。请稍后重试。", comment: "Update error: hash/detail mismatch"),
                latestVersion,
                detailVersion
            )
        case .downloadedFileSizeMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("下载文件大小校验失败（期望 %@，实际 %@）。", comment: "Update error: downloaded size mismatch"),
                "\(expected)",
                "\(got)"
            )
        case .downloadedFileHashMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("下载文件 SHA-256 校验失败。\n期望：%@\n实际：%@", comment: "Update error: downloaded hash mismatch"),
                expected,
                got
            )
        case .downloadedAssetStillPropagating(let tag):
            return String(
                format: NSLocalizedString("检测到 %@ 的安装包刚更新，下载节点仍在同步。请稍后重新检查更新后再试。", comment: "Update error: asset still propagating"),
                tag
            )
        case .missingReleaseSignature(let version):
            return String(
                format: NSLocalizedString("更新包缺少官方 Ed25519 签名（版本 %@），已拒绝安装。", comment: "Update error: missing ed25519 release signature"),
                version
            )
        case .invalidReleaseSignature(let reason):
            return String(
                format: NSLocalizedString("更新包 Ed25519 签名校验失败（%@），已拒绝安装。请从 deckclip.app 下载最新版本。", comment: "Update error: invalid ed25519 release signature"),
                reason
            )
        case .updateDowngradeBlocked(let current, let candidate):
            return String(
                format: NSLocalizedString("已阻止安装非更新版本（当前 %@，目标 %@）。", comment: "Update error: downgrade blocked"),
                current,
                candidate
            )
        case .stagedBundleVersionMismatch(let expected, let got):
            return String(
                format: NSLocalizedString("安装包内部版本号与发布声明不一致（期望 %@，实际 %@），已阻止安装。", comment: "Update error: staged bundle version mismatch"),
                expected,
                got ?? "nil"
            )
        case .downloadSizeLimitExceeded(let limit):
            return String(
                format: NSLocalizedString("更新文件体积超过安全上限（%@ 字节），已中止下载。", comment: "Update error: download size limit exceeded"),
                "\(limit)"
            )
        case .installDirectoryNotWritable(let dmgPath):
            return String(
                format: NSLocalizedString("当前安装目录不可写，Deck 不再请求管理员脚本提权安装。已为你打开校验通过的安装包（%@），请手动拖入「应用程序」或使用 Homebrew 更新。", comment: "Update error: destination directory not writable, open verified DMG"),
                dmgPath
            )
        }
    }
}
