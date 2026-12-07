// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

enum FeedbackEmailSource: String {
    case settings = "settings_feedback"
    case clipboardPanel = "clipboard_panel_feedback"
}

@MainActor
final class FeedbackEmailService {
    static let shared = FeedbackEmailService()

    private let recipient = "feedback@deckclip.app"
    private let webFeedbackHost = "deckclip.app"

    private init() {}

    func composeFeedbackEmail(source: FeedbackEmailSource) {
        // Enter `runModal` only after returning from the current event handling. Calling it synchronously from a SwiftUI button (e.g. in Settings)
        // nests a modal event loop, so the panel content (SwiftUI buttons) stops receiving mouse events while the title-bar close button still works.
        Task { @MainActor in
            let dialog = FeedbackDestinationDialog()
            guard let destination = dialog.runModal() else {
                return
            }

            switch destination {
            case .email:
                composeEmailFeedback(source: source)
            case .web:
                openWebFeedback(source: source)
            case .survey:
                openSurvey()
            }
        }
    }

    private func composeEmailFeedback(source: FeedbackEmailSource) {
        let subject = NSLocalizedString("Deck 反馈", comment: "Feedback email subject")
        guard let service = NSSharingService(named: .composeEmail) else {
            openMailApp()
            return
        }

        let diagnostics = buildDiagnostics(source: source)
        let items: [Any] = [plainBody(from: diagnostics)]

        service.recipients = [recipient]
        service.subject = subject
        service.perform(withItems: items)
    }

    private func openWebFeedback(source: FeedbackEmailSource) {
        let diagnostics = buildDiagnostics(source: source)
        guard let url = buildFeedbackURL(diagnostics: diagnostics) else {
            return
        }

        NSWorkspace.shared.open(url)
    }

    private func openSurvey() {
        NSWorkspace.shared.open(DeckSupportLinks.localizedSurveyURL)
    }

    private func buildFeedbackURL(diagnostics: FeedbackDiagnostics) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = webFeedbackHost
        components.path = feedbackPathForCurrentLanguage()
        components.queryItems = [
            URLQueryItem(name: "source", value: "app"),
            queryItem(name: "machine_name", value: diagnostics.machineName),
            queryItem(name: "system_version", value: diagnostics.systemVersion),
            queryItem(name: "model", value: diagnostics.model),
            queryItem(name: "app_version", value: diagnostics.appVersion),
            queryItem(name: "date", value: diagnostics.dateString),
            queryItem(name: "locale", value: diagnostics.locale),
            queryItem(name: "time_zone", value: diagnostics.timeZone)
        ].compactMap { $0 }
        return components.url
    }

    private func feedbackPathForCurrentLanguage() -> String {
        let candidates = Bundle.main.preferredLocalizations + Locale.preferredLanguages
        for candidate in candidates {
            let value = candidate.lowercased()
            if value.hasPrefix("zh") {
                return "/zh-cn/feedback"
            }
            if value.hasPrefix("en") {
                return "/feedback"
            }
        }
        return "/feedback"
    }

    private func queryItem(name: String, value: String) -> URLQueryItem? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URLQueryItem(name: name, value: trimmed)
    }

    private func openMailApp() {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail") else {
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration, completionHandler: nil)
    }

    private func plainBody(from diagnostics: FeedbackDiagnostics) -> NSAttributedString {
        let text = plainText(from: diagnostics)
        return NSAttributedString(string: text)
    }

    private func plainText(from diagnostics: FeedbackDiagnostics) -> String {
        let prompt = String(localized: "告诉我们您的想法", comment: "Feedback email: prompt above user-editable area")
        let tip = String(
            localized: "可附上截图或短视频，便于我们定位问题。",
            comment: "Feedback email: optional tip after prompt"
        )
        let footer = String(
            localized: "— 以下为 Deck 自动附加的诊断信息 —",
            comment: "Feedback email: separator before diagnostics block"
        )
        return """
        \(prompt)



        \(tip)

        \(footer)

        Ticket: \(diagnostics.ticketId)
        From: \(diagnostics.source)
        Name: \(diagnostics.machineName)
        System: \(diagnostics.systemName)
        Full Version: \(diagnostics.systemVersion)
        Model: \(diagnostics.model)
        App Version: \(diagnostics.appVersion)
        Date: \(diagnostics.dateString)
        Locale: \(diagnostics.locale)
        TimeZone: \(diagnostics.timeZone)
        Generated: \(diagnostics.printedAt)
        """
    }

    private func buildDiagnostics(source: FeedbackEmailSource) -> FeedbackDiagnostics {
        let now = Date()
        return FeedbackDiagnostics(
            source: source.rawValue,
            machineName: Host.current().localizedName ?? "",
            systemName: "macOS",
            systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            model: hardwareModel(),
            appVersion: appVersionString(),
            dateString: dateString(now),
            locale: currentAppLocaleIdentifier(),
            timeZone: TimeZone.current.identifier,
            printedAt: isoString(now),
            ticketId: shortTicketId()
        )
    }

    private func appVersionString() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        return "\(version)(\(build))"
    }

    private func currentAppLocaleIdentifier() -> String {
        let candidates = Bundle.main.preferredLocalizations + Locale.preferredLanguages
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return Locale.current.identifier
    }

    private func hardwareModel() -> String {
        var size: size_t = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else {
            return "Mac"
        }

        var model = [CChar](repeating: 0, count: Int(size))
        guard sysctlbyname("hw.model", &model, &size, nil, 0) == 0 else {
            return "Mac"
        }

        return String(
            decoding: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )
    }

    private func dateString(_ date: Date) -> String {
        Self.threadLocalDateFormatter.string(from: date)
    }

    private func isoString(_ date: Date) -> String {
        Self.threadLocalISO8601Formatter.string(from: date)
    }

    // MARK: - Cached formatters (thread-local)

    private static var threadLocalDateFormatter: DateFormatter {
        let key = "com.deck.feedback.dateFormatter"
        if let cached = Thread.current.threadDictionary[key] as? DateFormatter {
            return cached
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        Thread.current.threadDictionary[key] = formatter
        return formatter
    }

    private static var threadLocalISO8601Formatter: ISO8601DateFormatter {
        let key = "com.deck.feedback.iso8601Formatter"
        if let cached = Thread.current.threadDictionary[key] as? ISO8601DateFormatter {
            return cached
        }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        Thread.current.threadDictionary[key] = formatter
        return formatter
    }

    private func shortTicketId() -> String {
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        return String(raw.prefix(8)).uppercased()
    }
}

private struct FeedbackDiagnostics {
    let source: String
    let machineName: String
    let systemName: String
    let systemVersion: String
    let model: String
    let appVersion: String
    let dateString: String
    let locale: String
    let timeZone: String
    let printedAt: String
    let ticketId: String
}
