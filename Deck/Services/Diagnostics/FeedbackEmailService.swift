// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import Darwin
import SwiftUI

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

private enum FeedbackDestination {
    case email
    case web
    case survey
}

@MainActor
private final class FeedbackDestinationDialog: NSObject, NSWindowDelegate {
    private let panelContentSize = NSSize(width: 560, height: 360)
    private var selection: FeedbackDestination?
    private weak var window: NSWindow?

    func runModal() -> FeedbackDestination? {
        let panel = buildPanel()
        window = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.displayIfNeeded()
        centerPanelOnScreen(panel)
        let response = NSApp.runModal(for: panel)
        if response == .abort {
            return nil
        }
        return selection
    }

    func windowWillClose(_ notification: Notification) {
        if NSApp.modalWindow === window {
            NSApp.stopModal(withCode: .abort)
        }
    }

    private func choose(_ destination: FeedbackDestination) {
        selection = destination
        guard let window else { return }
        NSApp.stopModal(withCode: .OK)
        window.orderOut(nil)
    }

    private func cancel() {
        guard let window else { return }
        NSApp.stopModal(withCode: .abort)
        window.orderOut(nil)
    }

    private func buildPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelContentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .modalPanel
        panel.collectionBehavior = [.moveToActiveSpace]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.contentViewController = NSHostingController(
            rootView: FeedbackDestinationView(
                onChooseEmail: { [weak self] in self?.choose(.email) },
                onChooseWeb: { [weak self] in self?.choose(.web) },
                onChooseSurvey: { [weak self] in self?.choose(.survey) },
                onCancel: { [weak self] in self?.cancel() }
            )
        )
        panel.setContentSize(panelContentSize)
        panel.contentView?.layoutSubtreeIfNeeded()
        centerPanelOnScreen(panel)
        return panel
    }

    private func centerPanelOnScreen(_ panel: NSPanel) {
        let targetScreen = screenContainingMouseLocation()
            ?? NSApp.keyWindow?.screen
            ?? NSApp.mainWindow?.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen else { return }

        let visibleFrame = screen.frame
        let panelFrame = panel.frame
        let origin = NSPoint(
            x: visibleFrame.midX - panelFrame.width / 2,
            y: visibleFrame.midY - panelFrame.height / 2
        )
        panel.setFrameOrigin(origin)
    }

    private func screenContainingMouseLocation() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
    }
}

private struct FeedbackDestinationView: View {
    let onChooseEmail: () -> Void
    let onChooseWeb: () -> Void
    let onChooseSurvey: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "选择反馈方式"))
                    .font(.system(size: 20, weight: .semibold))
                Text(String(localized: "您可以继续使用邮件反馈，或打开网页反馈页并自动附带设备信息。"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 14) {
                optionButton(
                    title: String(localized: "使用邮件反馈"),
                    subtitle: String(localized: "通过默认邮件客户端联系 Deck 团队"),
                    systemImage: "envelope"
                ) {
                    onChooseEmail()
                }

                optionButton(
                    title: String(localized: "打开网页报告信息"),
                    subtitle: String(localized: "在浏览器中填写反馈，并自动附带设备信息"),
                    systemImage: "globe"
                ) {
                    onChooseWeb()
                }
            }

            surveyButton {
                onChooseSurvey()
            }

            HStack {
                Spacer()
                Button(String(localized: "取消")) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func optionButton(title: String, subtitle: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.primary)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func surveyButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "questionmark.bubble")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "问卷调查"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(String(localized: "花 1 分钟告诉我们您的使用体验，帮助我们改进服务质量"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
