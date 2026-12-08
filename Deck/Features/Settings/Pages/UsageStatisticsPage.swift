// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// How much is copied, of which types and from which apps. A protected history needs authentication first.
struct UsageStatisticsPage: View {
    @State private var isLocked = DeckUserDefaults.securityModeEnabled
    @State private var attempt = 0
    @State private var usage: Usage?
    @State private var apps: [AppShare]?

    var body: some View {
        SettingsPage {
            SettingsSubpageHeader(title: NSLocalizedString("统计", comment: "Statistics title"))

            if isLocked {
                lockedSection
            } else if let usage {
                if usage.total == 0 {
                    SettingsSection {
                        SettingsEmptyRow(title: NSLocalizedString("没有记录", comment: "Statistics: the clipboard history is empty"))
                    }
                } else {
                    sections(for: usage)
                }
            }
        }
        .task(id: attempt) { await open() }
        .onDisappear {
            // Counting apps reads the whole history; let go of the pages it left in memory.
            Task(priority: .utility) { await DeckSQLManager.shared.shrinkMemory() }
        }
    }

    private var lockedSection: some View {
        SettingsSection {
            SettingsEmptyRow(title: NSLocalizedString("若要查看统计，请验证身份。", comment: "Statistics: locked while biometric protection is on"))
            Button(NSLocalizedString("验证身份", comment: "Statistics: authenticate button")) {
                attempt += 1
            }
            .buttonStyle(SettingsButtonStyle())
            .frame(maxWidth: .infinity)
            .padding(.bottom, 18)
        }
    }

    @ViewBuilder
    private func sections(for usage: Usage) -> some View {
        SettingsSection(NSLocalizedString("剪贴板记录", comment: "Clipboard items")) {
            HStack(spacing: 0) {
                StatisticsFigure(label: NSLocalizedString("今天", comment: "Statistics: copied today"), value: usage.today)
                StatisticsFigure(label: NSLocalizedString("最近 7 天", comment: "Statistics: copied in the last 7 days"), value: usage.week)
                StatisticsFigure(label: NSLocalizedString("全部", comment: "Statistics: all clipboard items"), value: usage.total)
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, 14)

            SettingsDivider()

            StatisticsWeekChart(days: usage.days)
                .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                .padding(.top, 14)
                .padding(.bottom, 12)
        }

        SettingsSection(NSLocalizedString("内容类型", comment: "Content types")) {
            ForEach(usage.types) { share in
                StatisticsShareRow(
                    icon: SettingsItemIcon(source: .symbol(share.type.icon)),
                    title: share.type.displayName,
                    count: share.count,
                    total: usage.total,
                    showDivider: share.id != usage.types.last?.id
                )
            }
        }

        if apps?.isEmpty != true {
            SettingsSection(
                NSLocalizedString("常用 App", comment: "Statistics: the apps most items are copied from"),
                footer: NSLocalizedString("统计数据仅在此 Mac 上计算。", comment: "Statistics: computed locally")
            ) {
                if let apps {
                    ForEach(apps) { app in
                        StatisticsShareRow(
                            icon: SettingsItemIcon(source: .app(bundleIdentifier: nil, path: app.path, fallbackSymbol: "app.fill")),
                            title: app.name,
                            count: app.count,
                            total: usage.total,
                            showDivider: app.id != apps.last?.id
                        )
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                }
            }
        }
    }

    private func open() async {
        if isLocked {
            let reason = NSLocalizedString("验证身份以查看统计", comment: "Authenticate to view statistics")
            guard await SecurityService.shared.authenticate(reason: reason) else { return }
            isLocked = false
        }
        usage = await Usage.load()
        let mostUsed = await DeckSQLManager.shared.mostUsedApps(limit: 5)
        guard !Task.isCancelled else { return }
        apps = mostUsed.map(AppShare.init)
    }
}

// MARK: - Figures

private struct Usage {
    struct Day: Identifiable {
        let date: Date
        let count: Int

        var id: Date { date }
    }

    struct TypeShare: Identifiable {
        let type: ClipItemType
        let count: Int

        var id: ClipItemType { type }
    }

    let total: Int
    /// The last seven days, today at the end.
    let days: [Day]
    let types: [TypeShare]

    var today: Int { days.last?.count ?? 0 }
    var week: Int { days.reduce(0) { $0 + $1.count } }

    static func load() async -> Usage {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let starts = (-6...1).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let ranges = zip(starts, starts.dropFirst()).map { Int64($0.timeIntervalSince1970)..<Int64($1.timeIntervalSince1970) }
        let counts = await DeckSQLManager.shared.usageCounts(in: ranges)
        return Usage(
            total: counts.total,
            days: zip(starts, counts.ranges).map { Day(date: $0, count: $1) },
            types: counts.types.compactMap { row in ClipItemType(rawValue: row.name).map { TypeShare(type: $0, count: row.count) } }
        )
    }
}

private struct AppShare: Identifiable {
    let path: String
    let name: String
    let count: Int

    var id: String { path }

    init(_ usage: DeckSQLManager.AppUsage) {
        path = usage.path
        name = FileManager.default.displayName(atPath: usage.path).replacingOccurrences(of: ".app", with: "")
        count = usage.count
    }
}

private struct StatisticsFigure: View {
    let label: String
    let value: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: SettingsMetrics.subtitleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
            Text(value.formatted())
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(SettingsColors.textPrimary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// One bar for each day. Today stands out, the other days are grey.
private struct StatisticsWeekChart: View {
    let days: [Usage.Day]
    private let barHeight: CGFloat = 92

    var body: some View {
        let highest = max(days.map(\.count).max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(days) { day in
                let isToday = day.id == days.last?.id
                VStack(spacing: 5) {
                    Text(day.count.formatted())
                        .font(.system(size: 11, weight: isToday ? .medium : .regular))
                        .monospacedDigit()
                        .foregroundStyle(isToday ? SettingsColors.textPrimary : SettingsColors.textSecondary)
                    UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .continuous)
                        .fill(isToday ? SettingsColors.accentButton : StatisticsColors.quietBar)
                        .frame(width: 24, height: max(2, barHeight * CGFloat(day.count) / CGFloat(highest)))
                    Text(isToday ? NSLocalizedString("今天", comment: "Statistics: copied today") : day.date.formatted(.dateTime.weekday(.abbreviated)))
                        .font(.system(size: 11))
                        .foregroundStyle(isToday ? SettingsColors.textPrimary : SettingsColors.textSecondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(day.date.formatted(.dateTime.weekday(.wide)))
                .accessibilityValue(String.localizedStringWithFormat(NSLocalizedString("%d 条", comment: "Item count"), day.count))
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// A type or an app, and its share of all items as a bar.
private struct StatisticsShareRow: View {
    let icon: SettingsItemIcon
    let title: String
    let count: Int
    let total: Int
    let showDivider: Bool

    var body: some View {
        let share = Double(count) / Double(max(total, 1))
        SettingsItemRow(icon: icon, title: title, showDivider: showDivider) {
            HStack(spacing: 12) {
                SettingsFractionBar(fraction: share, width: 140)
                Text(count.formatted())
                    .foregroundStyle(SettingsColors.textPrimary)
                    .frame(minWidth: 52, alignment: .trailing)
                Text(percentage(share))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .frame(width: 38, alignment: .trailing)
            }
            .font(.system(size: SettingsMetrics.titleFontSize))
            .monospacedDigit()
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func percentage(_ share: Double) -> String {
        let format = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0))
        return share < 0.005 ? "<" + 0.01.formatted(format) : share.formatted(format)
    }
}

private enum StatisticsColors {
    static let quietBar = Color(lightOpacity: 0.16, darkOpacity: 0.22)
}
