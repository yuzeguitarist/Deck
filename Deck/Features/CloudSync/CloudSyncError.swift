// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum CloudSyncError: LocalizedError, @unchecked Sendable {
    case notSignedIn
    case syncDisabled
    case encryptionFailed
    case decryptionFailed
    case networkError(Error)
    case quotaExceeded
    case recordNotFound
    case cloudPayloadTooLarge(Int)
    case fileURLNotSyncable
    case unknownError(Error)
    
    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return NSLocalizedString("未登录 iCloud 账户", comment: "Not signed in to iCloud")
        case .syncDisabled:
            return NSLocalizedString("iCloud 同步已禁用", comment: "iCloud sync disabled")
        case .encryptionFailed:
            return NSLocalizedString("数据加密失败", comment: "Data encryption failed")
        case .decryptionFailed:
            return NSLocalizedString("数据解密失败", comment: "Data decryption failed")
        case .networkError(let error):
            return String(
                format: NSLocalizedString("网络错误: %@", comment: "Network error"),
                error.localizedDescription
            )
        case .quotaExceeded:
            return NSLocalizedString("iCloud 存储空间已满", comment: "iCloud storage full")
        case .recordNotFound:
            return NSLocalizedString("记录未找到", comment: "Record not found")
        case .cloudPayloadTooLarge(let bytes):
            return String(
                format: NSLocalizedString("云同步数据过大 (%@ bytes)", comment: "Cloud payload too large"),
                "\(bytes)"
            )
        case .fileURLNotSyncable:
            return NSLocalizedString("文件类剪贴板项无法在本地解析为可同步内容", comment: "file URL item cannot be synced")
        case .unknownError(let error):
            return String(
                format: NSLocalizedString("未知错误: %@", comment: "Unknown error"),
                error.localizedDescription
            )
        }
    }
}
