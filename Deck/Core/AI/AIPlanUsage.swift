// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// How much of a plan's allowance is used, read from what each provider reports:
// Claude Code's answer to a usage request, the ChatGPT usage endpoint, and the
// Antigravity CLI's usage command. None of them runs a model.

import Foundation

nonisolated struct AIPlanUsage: Equatable, Sendable {
    enum Span: Int, Comparable, Sendable {
        case fiveHours
        case weekly
        case monthly

        static func < (lhs: Span, rhs: Span) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        var title: String {
            switch self {
            case .fiveHours: return NSLocalizedString("5 小时", comment: "AI settings: five-hour plan window")
            case .weekly: return NSLocalizedString("每周", comment: "AI settings: weekly plan window")
            case .monthly: return NSLocalizedString("每月", comment: "AI settings: monthly plan window")
            }
        }
    }

    struct Window: Equatable, Sendable {
        var span: Span
        /// From 0 to 1.
        var used: Double
        var resetsAt: Date?
    }

    /// Shortest span first.
    var windows: [Window]
    /// The plan as the reply names it, e.g. "max" or "pro".
    var plan: String?
    var readAt: Date

    /// The windows as they stand at `now`: one past its reset time has started over.
    func windows(at now: Date) -> [Window] {
        windows.map { window in
            guard let resetsAt = window.resetsAt, resetsAt <= now else { return window }
            return Window(span: window.span, used: 0, resetsAt: nil)
        }
    }

    /// The window closest to its limit at `now`.
    func fullest(at now: Date) -> Window? {
        windows(at: now).max { $0.used < $1.used }
    }
}

nonisolated enum AIPlanUsageReader {
    /// Claude Code's reply to a `get_usage` control request: one line of its stream output.
    static func claude(_ line: Data, readAt: Date) -> AIPlanUsage? {
        guard let object = json(line), isControlResponse(object),
              let response = object["response"] as? [String: Any], response["subtype"] as? String == "success",
              let body = response["response"] as? [String: Any],
              let limits = body["rate_limits"] as? [String: Any] else { return nil }
        let spans: [(String, AIPlanUsage.Span)] = [("five_hour", .fiveHours), ("seven_day", .weekly)]
        let windows = spans.compactMap { key, span -> AIPlanUsage.Window? in
            guard let window = limits[key] as? [String: Any],
                  let percent = number(window["utilization_precise"]) ?? number(window["utilization"]) else { return nil }
            return AIPlanUsage.Window(span: span, used: fraction(percent / 100), resetsAt: date(window["resets_at"]))
        }
        guard !windows.isEmpty else { return nil }
        return AIPlanUsage(windows: windows, plan: nonEmpty(body["subscription_type"] as? String), readAt: readAt)
    }

    /// The limits Claude Code reports while it answers (a `rate_limit_event`). Utilization is a
    /// fraction here, where the usage request gives a percentage.
    static func claudeRateLimits(_ event: [String: Any], readAt: Date) -> AIPlanUsage? {
        guard let info = event["rate_limit_info"] as? [String: Any] else { return nil }
        let spans: [(String, AIPlanUsage.Span)] = [("five_hour", .fiveHours), ("seven_day", .weekly)]
        var reported: [(key: String, window: [String: Any])] = []
        if let unified = info["unifiedWindows"] as? [String: Any] {
            reported = spans.compactMap { key, _ in (unified[key] as? [String: Any]).map { (key, $0) } }
        } else if let type = info["rateLimitType"] as? String {
            reported = [(type, info)]
        }
        let windows = reported.compactMap { key, window -> AIPlanUsage.Window? in
            guard let span = spans.first(where: { $0.0 == key })?.1, let used = number(window["utilization"]) else { return nil }
            return AIPlanUsage.Window(span: span, used: fraction(used), resetsAt: date(window["resetsAt"]))
        }
        guard !windows.isEmpty else { return nil }
        return AIPlanUsage(windows: windows.sorted { $0.span < $1.span }, plan: nil, readAt: readAt)
    }

    /// Whether a line of Claude Code's stream output answers a control request.
    static func isControlResponse(_ line: Data) -> Bool {
        json(line).map(isControlResponse) ?? false
    }

    /// The body of the ChatGPT usage endpoint (`/backend-api/wham/usage`).
    static func chatGPT(_ data: Data, readAt: Date) -> AIPlanUsage? {
        guard let object = json(data), let limit = object["rate_limit"] as? [String: Any] else { return nil }
        let windows = ["primary_window", "secondary_window"].compactMap { key -> AIPlanUsage.Window? in
            guard let window = limit[key] as? [String: Any], let percent = number(window["used_percent"]) else { return nil }
            let seconds = number(window["limit_window_seconds"]) ?? 0
            let span: AIPlanUsage.Span = seconds > 7 * 86_400 ? .monthly : seconds >= 86_400 ? .weekly : .fiveHours
            let resetsAt = number(window["reset_at"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
            return AIPlanUsage.Window(span: span, used: fraction(percent / 100), resetsAt: resetsAt)
        }
        guard !windows.isEmpty else { return nil }
        return AIPlanUsage(windows: windows.sorted { $0.span < $1.span }, plan: nonEmpty(object["plan_type"] as? String), readAt: readAt)
    }

    /// `agy -p /usage --output-format json`: the windows of the Gemini group.
    static func antigravity(_ text: String, readAt: Date) -> AIPlanUsage? {
        guard let object = json(Data(text.utf8)), (object["status"] as? String)?.uppercased() == "SUCCESS",
              let command = object["command"] as? [String: Any], command["name"] as? String == "usage",
              let groups = (command["data"] as? [String: Any])?["groups"] as? [[String: Any]] else { return nil }
        var windows: [AIPlanUsage.Window] = []
        for group in groups where (group["name"] as? String)?.lowercased().hasPrefix("gemini") == true {
            for bucket in group["buckets"] as? [[String: Any]] ?? [] {
                guard let remaining = number(bucket["remaining_fraction"]), remaining.isFinite else { continue }
                let span: AIPlanUsage.Span
                switch (bucket["window"] as? String)?.lowercased() {
                case "5h": span = .fiveHours
                case "weekly": span = .weekly
                case "monthly": span = .monthly
                default: continue
                }
                windows.append(AIPlanUsage.Window(span: span, used: fraction(1 - remaining), resetsAt: date(bucket["reset_time"])))
            }
        }
        guard !windows.isEmpty else { return nil }
        return AIPlanUsage(windows: windows.sorted { $0.span < $1.span }, plan: nil, readAt: readAt)
    }

    // MARK: Shared

    private static func isControlResponse(_ object: [String: Any]) -> Bool {
        object["type"] as? String == "control_response"
    }

    private static func json(_ data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private static func fraction(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    /// ISO 8601, with any number of fractional digits, or seconds since 1970. The start of 1970
    /// itself stands for "no time".
    private static func date(_ value: Any?) -> Date? {
        if let seconds = number(value) {
            return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        }
        guard let text = value as? String else { return nil }
        let whole = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        guard let date = ISO8601DateFormatter().date(from: whole), date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
