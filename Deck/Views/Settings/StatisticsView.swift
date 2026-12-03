// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Charts

struct StatisticsView: View {
    @State private var stats: ClipboardStatistics?
    @State private var isLoading = true

    // Heavy Foundation formatters are expensive to create.
    // Cache them to avoid occasional UI hitches when the view refreshes.
    private static let weekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = "E"
        return formatter
    }()

    private static let decimalFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        return formatter
    }()

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsSectionHeader(
                    title: NSLocalizedString("统计", comment: "Statistics title"),
                    subtitle: NSLocalizedString("使用情况与数据分析", comment: "Usage and data analysis subtitle")
                ) {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 10))
                        Text(NSLocalizedString("本地处理", comment: "Local processing"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(SettingsColors.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(SettingsColors.surfaceVariant)
                    .clipShape(Capsule())
                }
                .padding(.bottom, -6)

                if isLoading {
                    SettingsCard {
                        HStack {
                            Spacer()
                            VStack(spacing: 12) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(NSLocalizedString("正在计算统计数据...", comment: "Calculating statistics"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(SettingsColors.textSecondary)
                            }
                            .padding(.vertical, 40)
                            Spacer()
                        }
                    }
                } else if let stats = stats {
                    statsContent(stats)
                }
            }
        }
        .task {
            await loadStatistics()
        }
        .onDisappear {
            // Encourage SQLite to release one-off page caches after expensive reads.
            Task(priority: .utility) {
                await DeckSQLManager.shared.shrinkMemory()
            }
        }
    }

    @ViewBuilder
    private func statsContent(_ stats: ClipboardStatistics) -> some View {
        SettingsCard {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    overviewStat(
                        label: NSLocalizedString("总记录数", comment: "Total records"),
                        value: formatNumber(stats.totalCount)
                    )

                    Rectangle()
                        .fill(SettingsColors.divider)
                        .frame(width: 1)
                        .padding(.vertical, 12)

                    overviewStat(
                        label: NSLocalizedString("今日复制", comment: "Copied today"),
                        value: formatNumber(stats.todayCount)
                    )

                    Rectangle()
                        .fill(SettingsColors.divider)
                        .frame(width: 1)
                        .padding(.vertical, 12)

                    overviewStat(
                        label: NSLocalizedString("本周复制", comment: "Copied this week"),
                        value: formatNumber(stats.weekCount)
                    )
                }
                .padding(.vertical, 20)

                Rectangle()
                    .fill(SettingsColors.divider)
                    .frame(height: 1)
                    .padding(.horizontal, 16)

                HStack(spacing: 4) {
                    Image(systemName: "internaldrive")
                        .font(.system(size: 10))
                        .foregroundStyle(SettingsColors.textTertiary)
                    Text("\(NSLocalizedString("数据库", comment: "Database")) \(formatBytes(stats.storageSize))")
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsColors.textTertiary)
                    Text("·")
                        .foregroundStyle(SettingsColors.textTertiary)
                    Text(String(format: NSLocalizedString("平均 %@/记录", comment: "Average per record"), formatBytes(stats.averageItemSize)))
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsColors.textTertiary)
                }
                .padding(.vertical, 10)
            }
        }

        SettingsSection(NSLocalizedString("内容类型分布", comment: "Content type distribution")) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 16) {
                    Chart(stats.typeDistribution, id: \.type) { item in
                        SectorMark(
                            angle: .value(NSLocalizedString("数量", comment: "Count"), item.count),
                            innerRadius: .ratio(0.55),
                            angularInset: 1.5
                        )
                        .foregroundStyle(by: .value(NSLocalizedString("类型", comment: "Type"), item.type))
                        .cornerRadius(4)
                    }
                    .chartLegend(.hidden)
                    .frame(width: 140, height: 140)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(stats.typeDistribution.enumerated()), id: \.element.type) { index, item in
                            let total = stats.typeDistribution.reduce(0) { $0 + $1.count }
                            let percentage = total > 0 ? Double(item.count) / Double(total) * 100 : 0
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(typeColor(for: index, total: stats.typeDistribution.count))
                                    .frame(width: 7, height: 7)
                                Text(ClipItemType(rawValue: item.type)?.displayName ?? item.type)
                                    .font(.system(size: 12))
                                    .foregroundStyle(SettingsColors.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(item.count)")
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .foregroundStyle(SettingsColors.textSecondary)
                                Text(String(format: "%.0f%%", percentage))
                                    .font(.system(size: 11))
                                    .foregroundStyle(SettingsColors.textTertiary)
                                    .frame(width: 32, alignment: .trailing)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(16)
            }
        }

        SettingsSection(NSLocalizedString("常用应用", comment: "Top apps")) {
            VStack(alignment: .leading, spacing: 0) {
                let topAppList = Array(stats.topApps.prefix(5))
                let maxCount = topAppList.map(\.count).max() ?? 1
                let totalCount = topAppList.reduce(0) { $0 + $1.count }

                ForEach(Array(topAppList.enumerated()), id: \.element.appPath) { index, app in
                    VStack(spacing: 0) {
                        HStack(alignment: .center, spacing: 12) {
                            // App icon - centered against the combined text + progress bar
                            if !app.appPath.isEmpty {
                                Image(nsImage: IconCache.shared.icon(forFile: app.appPath))
                                    .resizable()
                                    .frame(width: 42, height: 42)
                            } else {
                                Image(systemName: "app")
                                    .font(.system(size: 24))
                                    .foregroundStyle(SettingsColors.textSecondary)
                                    .frame(width: 42, height: 42)
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(app.appName)
                                        .font(.system(size: 13))
                                        .foregroundStyle(SettingsColors.textPrimary)
                                        .lineLimit(1)

                                    Spacer()

                                    Text(String(format: NSLocalizedString("%lld 次", comment: "Times"), Int64(app.count)))
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(SettingsColors.textSecondary)

                                    let percent = totalCount > 0 ? Double(app.count) / Double(totalCount) * 100 : 0
                                    Text(String(format: "%.0f%%", percent))
                                        .font(.system(size: 11))
                                        .foregroundStyle(SettingsColors.textTertiary)
                                        .frame(width: 32, alignment: .trailing)
                                }

                                GeometryReader { geo in
                                    let ratio = maxCount > 0 ? CGFloat(app.count) / CGFloat(maxCount) : 0
                                    ZStack(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 2.5)
                                            .fill(SettingsColors.divider.opacity(0.5))
                                            .frame(height: 5)
                                        RoundedRectangle(cornerRadius: 2.5)
                                            .fill(
                                                LinearGradient(
                                                    colors: [SettingsColors.accent.opacity(0.7), SettingsColors.accent.opacity(0.4)],
                                                    startPoint: .leading,
                                                    endPoint: .trailing
                                                )
                                            )
                                            .frame(width: geo.size.width * ratio, height: 5)
                                    }
                                }
                                .frame(height: 5)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        if index < topAppList.count - 1 {
                            Rectangle()
                                .fill(SettingsColors.divider)
                                .frame(height: 0.5)
                                .padding(.leading, 70)
                                .padding(.trailing, 16)
                        }
                    }
                }
            }
        }

        SettingsSection(NSLocalizedString("最近 7 天活动", comment: "Last 7 days activity")) {
            VStack(alignment: .leading, spacing: 12) {
                Chart(stats.dailyActivity, id: \.date) { item in
                    BarMark(
                        x: .value(NSLocalizedString("日期", comment: "Date"), item.date, unit: .day),
                        y: .value(NSLocalizedString("数量", comment: "Count"), item.count),
                        width: .fixed(24)
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [SettingsColors.accent.opacity(0.8), SettingsColors.accent.opacity(0.4)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .cornerRadius(6)
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
                            .foregroundStyle(SettingsColors.divider)
                        AxisValueLabel()
                            .font(.system(size: 10))
                            .foregroundStyle(SettingsColors.textTertiary)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day)) { _ in
                        AxisValueLabel(format: .dateTime.weekday(.abbreviated))
                            .font(.system(size: 10))
                            .foregroundStyle(SettingsColors.textTertiary)
                    }
                }
                .frame(height: 150)
                .padding(16)
            }
        }
    }

    private func loadStatistics() async {
        isLoading = true

        if DeckUserDefaults.securityModeEnabled {
            let authenticated = await SecurityService.shared.authenticate(reason: NSLocalizedString("验证身份以查看统计数据", comment: "Authenticate to view statistics"))
            guard authenticated else {
                isLoading = false
                return
            }
        }

        let result = await StatisticsService.shared.generateStatistics()

        await MainActor.run {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                stats = result
                isLoading = false
            }
        }
    }

    private func formatDay(_ date: Date) -> String {
        StatisticsView.weekdayFormatter.string(from: date)
    }

    private func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        } else if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024)
        } else {
            return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
        }
    }

    private func formatNumber(_ number: Int) -> String {
        StatisticsView.decimalFormatter.string(from: NSNumber(value: number)) ?? "\(number)"
    }

    @ViewBuilder
    private func overviewStat(label: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .foregroundStyle(SettingsColors.textPrimary)
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(SettingsColors.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func typeColor(for index: Int, total: Int) -> Color {
        let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .cyan, .yellow, .red, .mint, .indigo]
        return palette[index % palette.count]
    }
}

struct ClipboardStatistics {
    let totalCount: Int
    let todayCount: Int
    let weekCount: Int
    let typeDistribution: [TypeCount]
    let topApps: [AppCount]
    let dailyActivity: [DailyCount]
    let storageSize: Int
    let averageItemSize: Int

    struct TypeCount {
        let type: String
        let count: Int
    }

    struct AppCount {
        let appName: String
        let appPath: String
        let count: Int
    }

    struct DailyCount {
        let date: Date
        let count: Int
    }
}

// MARK: - Statistics Service

final class StatisticsService {
    static let shared = StatisticsService()
    private nonisolated(unsafe) static let appNameCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 128
        return cache
    }()

    private init() {}

    func generateStatistics() async -> ClipboardStatistics {
        // Important: this method may be triggered from SwiftUI `.task {}` which runs on the
        // main actor. Move work off the main thread to avoid occasional UI stutters when:
        // - multiple SQLite queries run back-to-back
        // - Bundle / file IO happens (top apps + storage size)
        return await Task.detached(priority: .utility) {
            let now = Date()
            let calendar = Calendar.current
            let todayStart = calendar.startOfDay(for: now)

            // The "last 7 days" activity view is today plus the previous 6 days.
            let dayStartDates = (0..<7)
                .reversed()
                .compactMap { calendar.date(byAdding: .day, value: -$0, to: todayStart) }
            // "Copied this week" historically used a trailing 7 * 24h window.
            let weekStart = calendar.date(byAdding: .day, value: -7, to: now) ?? now

            let todayStartTs = Int64(todayStart.timeIntervalSince1970)
            let weekStartTs = Int64(weekStart.timeIntervalSince1970)
            let dayRanges = dayStartDates.map { startDate in
                let endDate = calendar.date(byAdding: .day, value: 1, to: startDate) ?? startDate
                return DeckSQLManager.TimestampRange(
                    start: Int64(startDate.timeIntervalSince1970),
                    end: Int64(endDate.timeIntervalSince1970)
                )
            }

            // Run independent reads in parallel to reduce wall-clock time.
            async let summaryTask = DeckSQLManager.shared.fetchStatisticsSummary(todayStart: todayStartTs, weekStart: weekStartTs)
            async let typeCountsTask = DeckSQLManager.shared.fetchTypeCounts()
            async let appPathCountsTask = DeckSQLManager.shared.fetchTopAppPaths(limit: 20)
            async let dailyCountsTask = DeckSQLManager.shared.fetchTimestampRangeCounts(dayRanges)

            let summary = await summaryTask
            let totalCount = summary.total
            let todayCount = summary.today
            let weekCount = summary.week

            let rawTypeCounts = await typeCountsTask
            let typeDistribution = await MainActor.run {
                rawTypeCounts
                    .map { raw in
                        let display = ClipItemType(rawValue: raw.type)?.displayName ?? raw.type
                        return ClipboardStatistics.TypeCount(type: display, count: raw.count)
                    }
                    .sorted { $0.count > $1.count }
            }

            let appPathCounts = await appPathCountsTask
            let topApps = appPathCounts.map { row in
                ClipboardStatistics.AppCount(
                    appName: Self.resolveAppName(appPath: row.appPath),
                    appPath: row.appPath,
                    count: row.count
                )
            }
            await Self.prewarmTopAppIcons(topApps)

            // Build last-7-days activity from SQLite range counts instead of
            // materializing every recent timestamp in Swift.
            let dailyCounts = await dailyCountsTask
            let dailyActivity = zip(dayStartDates, dailyCounts).map {
                ClipboardStatistics.DailyCount(date: $0.0, count: $0.1)
            }

            let basePath = await MainActor.run {
                DeckSQLManager.shared.getStorageDirectory()
            }
            let storageSize = Self.calculateStorageSize(basePath: basePath)
            let averageItemSize = totalCount == 0 ? 0 : storageSize / totalCount

            return ClipboardStatistics(
                totalCount: totalCount,
                todayCount: todayCount,
                weekCount: weekCount,
                typeDistribution: typeDistribution,
                topApps: topApps,
                dailyActivity: dailyActivity,
                storageSize: storageSize,
                averageItemSize: averageItemSize
            )
        }.value
    }

    private nonisolated static func resolveAppName(appPath: String) -> String {
        if appPath.isEmpty {
            return NSLocalizedString("未知", comment: "Unknown")
        }

        let cacheKey = appPath as NSString
        if let cached = appNameCache.object(forKey: cacheKey) {
            return cached as String
        }

        if let bundle = Bundle(path: appPath) {
            if let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
               !displayName.isEmpty {
                appNameCache.setObject(displayName as NSString, forKey: cacheKey)
                return displayName
            }
            if let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
               !name.isEmpty {
                appNameCache.setObject(name as NSString, forKey: cacheKey)
                return name
            }
        }

        // Fallback: use file name without extension, e.g. "/Applications/Safari.app" -> "Safari"
        let fallback = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
        appNameCache.setObject(fallback as NSString, forKey: cacheKey)
        return fallback
    }

    @MainActor
    private static func prewarmTopAppIcons(_ topApps: [ClipboardStatistics.AppCount]) {
        for app in topApps.prefix(5) where !app.appPath.isEmpty {
            _ = IconCache.shared.icon(forFile: app.appPath)
        }
    }

    private nonisolated static func calculateStorageSize(basePath: String) -> Int {
        let dbPath = (basePath as NSString).appendingPathComponent("Deck.sqlite3")
        let fileManager = FileManager.default
        let suffixes = ["", "-wal", "-shm"]
        var totalSize = 0

        for suffix in suffixes {
            let path = dbPath + suffix
            guard let attributes = try? fileManager.attributesOfItem(atPath: path) else { continue }
            if let size = attributes[.size] as? Int {
                totalSize += size
            } else if let size = attributes[.size] as? NSNumber {
                totalSize += size.intValue
            }
        }

        return totalSize
    }
}
