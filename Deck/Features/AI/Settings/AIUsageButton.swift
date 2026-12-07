// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// How full a plan is: a ring at the end of its row, and a card with each window.
struct AIUsageButton: View {
    let provider: AIProviderType
    let usage: AIPlanUsage
    let account: AIAccountStore.Account

    var body: some View {
        let help = NSLocalizedString("额度", comment: "AI settings: plan usage button")
        SettingsCardTrigger {
            AIUsageCard(provider: provider, usage: usage, account: account)
        } label: { isOpen in
            AIUsageFace(fraction: usage.fullest(at: Date())?.used ?? 0, isOpen: isOpen)
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct AIUsageFace: View {
    let fraction: Double
    let isOpen: Bool
    @State private var isHovered = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(SettingsColors.controlPressed, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(fraction, 0.03))
                .stroke(fraction >= 1 ? SettingsColors.danger : SettingsColors.textPrimary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 14, height: 14)
        .frame(width: 28, height: 24)
        .background {
            RoundedRectangle(cornerRadius: SettingsQuietButtonStyle.cornerRadius, style: .continuous)
                .fill(isOpen ? SettingsColors.controlPressed : (isHovered ? SettingsColors.controlHover : .clear))
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

/// The plan, the account, and how much of each window is used.
private struct AIUsageCard: View {
    let provider: AIProviderType
    let usage: AIPlanUsage
    let account: AIAccountStore.Account

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SettingsColors.textPrimary)
            if let email = account.email {
                Text(email)
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .padding(.top, 2)
            }
            ForEach(usage.windows(at: now), id: \.span) { window in
                HStack(spacing: 12) {
                    Text(Self.title(of: window.span))
                        .font(.system(size: 12.5))
                        .foregroundStyle(SettingsColors.textPrimary)
                    Spacer(minLength: 0)
                    Text(String(format: NSLocalizedString("已用 %d%%", comment: "AI settings: share of a plan window used"), Int((window.used * 100).rounded())))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(SettingsColors.textSecondary)
                }
                .padding(.top, 12)
                AIUsageBar(fraction: window.used)
                    .padding(.top, 6)
            }
            if let resetsAt = usage.fullest(at: now)?.resetsAt {
                Text(String(format: NSLocalizedString("%@ 重置", comment: "AI settings: when the fullest plan window starts over"), Self.resetTime(resetsAt, now: now)))
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .padding(.top, 10)
            }
            Text(Self.readTime(usage.readAt, now: now))
                .font(.system(size: 11.5))
                .foregroundStyle(SettingsColors.textTertiary)
                .padding(.top, 10)
        }
        .padding(14)
        .frame(width: 256, alignment: .leading)
    }

    private var title: String {
        let plan = (provider == .chatgpt ? AIModelCatalog.chatGPTPlanName(usage.plan) : AIModelCatalog.planName(usage.plan)) ?? account.plan
        return [provider.settingsTitle, plan].compactMap { $0 }.joined(separator: " ")
    }

    private static func title(of span: AIPlanUsage.Span) -> String {
        switch span {
        case .fiveHours: return NSLocalizedString("5 小时", comment: "AI settings: five-hour plan window")
        case .weekly: return NSLocalizedString("每周", comment: "AI settings: weekly plan window")
        case .monthly: return NSLocalizedString("每月", comment: "AI settings: monthly plan window")
        }
    }

    /// The time today, the weekday and time within the week, else the date.
    private static func resetTime(_ date: Date, now: Date) -> String {
        let formatter = DateFormatter()
        if Calendar.current.isDate(date, inSameDayAs: now) {
            formatter.setLocalizedDateFormatFromTemplate("jmm")
        } else if date.timeIntervalSince(now) < 6 * 86_400 {
            formatter.setLocalizedDateFormatFromTemplate("EEEjmm")
        } else {
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
        }
        return formatter.string(from: date)
    }

    private static func readTime(_ date: Date, now: Date) -> String {
        guard now.timeIntervalSince(date) >= 60 else {
            return NSLocalizedString("刚刚更新", comment: "AI settings: plan usage read just now")
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return String(
            format: NSLocalizedString("%@更新", comment: "AI settings: how long ago plan usage was read"),
            formatter.localizedString(for: date, relativeTo: now)
        )
    }
}

private struct AIUsageBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(SettingsColors.controlPressed)
                Capsule()
                    .fill(fraction >= 1 ? SettingsColors.danger : SettingsColors.textPrimary)
                    .frame(width: max(proxy.size.width * fraction, fraction > 0 ? 6 : 0))
            }
        }
        .frame(height: 6)
    }
}
