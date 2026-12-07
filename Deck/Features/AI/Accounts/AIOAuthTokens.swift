// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct AIOAuthTokens: Codable, Sendable {
    var accessToken: String
    var refreshToken: String
    var idToken: String?
    var accountId: String?
    var userEmail: String?
    var expiresAt: Date?
    var updatedAt: Date

    var isAccessTokenExpired: Bool {
        guard let expiresAt else { return false }
        // Keep a 5-minute margin to avoid expiring right at the boundary.
        return Date().addingTimeInterval(300) >= expiresAt
    }
}

struct AIOAuthBrowserLoginStart: Sendable {
    let authorizeURL: URL
    let browserOpened: Bool
}

enum AIOAuthError: LocalizedError {
    case notLoggedIn
    case loginCancelled
    case loginInProgress
    case browserOpenFailed
    case authorizationFailed(String)
    case refreshFailed(String)
    case invalidTokenFile

    var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            return NSLocalizedString("ChatGPT 未登录，请先完成登录授权。", comment: "OAuth error: ChatGPT not logged in")
        case .loginCancelled:
            return NSLocalizedString("登录已取消。", comment: "OAuth error: login cancelled")
        case .loginInProgress:
            return NSLocalizedString("登录流程正在进行中，请稍候。", comment: "OAuth error: login in progress")
        case .browserOpenFailed:
            return NSLocalizedString("无法打开浏览器，请手动复制链接登录。", comment: "OAuth error: browser open failed")
        case .authorizationFailed(let reason):
            return String(format: NSLocalizedString("登录失败：%@", comment: "OAuth error: authorization failed"), reason)
        case .refreshFailed(let reason):
            return String(format: NSLocalizedString("刷新登录状态失败：%@", comment: "OAuth error: refresh failed"), reason)
        case .invalidTokenFile:
            return NSLocalizedString("登录状态文件损坏，请重新登录。", comment: "OAuth error: invalid token file")
        }
    }
}
