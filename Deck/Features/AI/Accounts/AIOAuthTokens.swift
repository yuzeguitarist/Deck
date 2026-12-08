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
            return NSLocalizedString("未登录 ChatGPT。请在 AI 设置中登录。", comment: "OAuth error: ChatGPT not logged in")
        case .loginCancelled:
            return NSLocalizedString("登录已取消。", comment: "OAuth error: login cancelled")
        case .loginInProgress:
            return NSLocalizedString("正在登录。请在浏览器中完成登录。", comment: "OAuth error: login in progress")
        case .browserOpenFailed:
            return NSLocalizedString("无法打开浏览器。请检查默认浏览器，然后重试。", comment: "OAuth error: browser open failed")
        case .authorizationFailed:
            return NSLocalizedString("无法登录 ChatGPT。请重试。", comment: "OAuth error: authorization failed")
        case .refreshFailed:
            return NSLocalizedString("无法更新 ChatGPT 登录状态。请检查网络连接，或重新登录。", comment: "OAuth error: refresh failed")
        case .invalidTokenFile:
            return NSLocalizedString("登录信息已损坏。请重新登录。", comment: "OAuth error: invalid token file")
        }
    }
}
