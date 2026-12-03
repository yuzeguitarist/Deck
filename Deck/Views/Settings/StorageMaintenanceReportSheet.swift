// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct StorageMaintenanceReportSheet: View {
    let report: StorageMaintenanceService.Report
    let onClose: () -> Void

    private var title: String {
        switch report.action {
        case .maintenance:
            return NSLocalizedString("整理完成", comment: "Maintenance completed")
        case .rollback:
            return NSLocalizedString("已撤回整理", comment: "Maintenance undone")
        }
    }

    private var headlineIcon: String {
        switch report.action {
        case .maintenance:
            return "wand.and.sparkles"
        case .rollback:
            return "arrow.uturn.backward.circle.fill"
        }
    }

    private var netBytesFreed: Int64 {
        max(report.storageBytesBefore - report.storageBytesAfter, 0) + max(report.binaryFreedBytes, 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    summaryCard
                    if report.deletedItemCount > 0 || report.orphanBlobFileCount > 0 {
                        changesCard
                    }
                    if report.removedLogFileCount > 0 || report.cacheBytesRemoved > 0 {
                        cleanupCard
                    }
                    if report.binaryCleanupAttempted || report.binaryCandidateFileCount > 0 {
                        binaryCard
                    }
                    databaseCard

                    if let snapshot = report.snapshot {
                        snapshotCard(snapshot)
                    }

                    if !report.warnings.isEmpty {
                        warningsCard
                    }
                }
                .padding(16)
            }

            Divider()

            footer
        }
        .frame(width: 520, height: 520)
        .background(SettingsColors.surface)
    }

    private var header: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(report.action == .maintenance ? SettingsColors.accent.opacity(0.12) : Color.orange.opacity(0.12))
                    .frame(width: 52, height: 52)
                Image(systemName: headlineIcon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(report.action == .maintenance ? SettingsColors.accent : .orange)
            }

            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(SettingsColors.textPrimary)

            Text(String(
                format: NSLocalizedString("用时 %@ · %@", comment: "Duration and time"),
                formatDuration(report.duration),
                formatDate(report.finishedAt)
            ))
                .font(.system(size: 12))
                .foregroundColor(SettingsColors.textTertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 16)
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button {
                onClose()
            } label: {
                Text(NSLocalizedString("关闭", comment: "Close"))
            }
            .buttonStyle(SettingsPrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }

    private var summaryCard: some View {
        SettingsSubCard(title: NSLocalizedString("本次结果", comment: "Summary title")) {
            MetricRow(label: NSLocalizedString("净释放空间", comment: "Net freed"), value: formatBytes(netBytesFreed))
            MetricRow(label: NSLocalizedString("整理前", comment: "Before cleanup"), value: formatBytes(report.storageBytesBefore))
            MetricRow(label: NSLocalizedString("整理后", comment: "After cleanup"), value: formatBytes(report.storageBytesAfter))
            if report.binaryFreedBytes > 0 {
                MetricRow(label: NSLocalizedString("应用瘦身释放", comment: "Binary slimming freed"), value: formatBytes(report.binaryFreedBytes))
            }

            if let snapshot = report.snapshot, snapshot.snapshotBytes > 0 {
                MetricRow(label: NSLocalizedString("快照占用", comment: "Snapshot size"), value: formatBytes(snapshot.snapshotBytes))
            }
        }
    }

    private var changesCard: some View {
        SettingsSubCard(title: NSLocalizedString("内容整理", comment: "Content cleanup")) {
            if report.deletedItemCount > 0 {
                MetricRow(
                    label: NSLocalizedString("删除记录", comment: "Deleted records"),
                    value: String(format: NSLocalizedString("%d 条", comment: "Count items"), report.deletedItemCount)
                )
                if report.expiredCandidateCount > 0 {
                    MetricRow(
                        label: NSLocalizedString("其中: 超出保留时长", comment: "Expired"),
                        value: String(format: NSLocalizedString("%d 条", comment: "Count items"), report.expiredCandidateCount)
                    )
                }
                if report.missingFileCandidateCount > 0 {
                    MetricRow(
                        label: NSLocalizedString("其中: 文件已不存在", comment: "Missing files"),
                        value: String(format: NSLocalizedString("%d 条", comment: "Count items"), report.missingFileCandidateCount)
                    )
                }
                if report.brokenBlobCandidateCount > 0 {
                    MetricRow(
                        label: NSLocalizedString("其中: 数据损坏", comment: "Corrupted data"),
                        value: String(format: NSLocalizedString("%d 条", comment: "Count items"), report.brokenBlobCandidateCount)
                    )
                }
            }

            if report.orphanBlobFileCount > 0 {
                MetricRow(
                    label: NSLocalizedString("清理孤立数据", comment: "Orphan cleanup"),
                    value: String(format: NSLocalizedString("%d 个", comment: "Count items"), report.orphanBlobFileCount)
                )
                if report.orphanBlobBytesRemoved > 0 {
                    MetricRow(label: NSLocalizedString("孤立数据释放", comment: "Orphan freed"), value: formatBytes(report.orphanBlobBytesRemoved))
                }
            }
        }
    }

    private var cleanupCard: some View {
        SettingsSubCard(title: NSLocalizedString("缓存与日志", comment: "Cache and logs")) {
            if report.removedLogFileCount > 0 {
                MetricRow(
                    label: NSLocalizedString("删除旧日志", comment: "Removed logs"),
                    value: String(format: NSLocalizedString("%d 个", comment: "Count items"), report.removedLogFileCount)
                )
            }
            if report.cacheBytesRemoved > 0 {
                MetricRow(label: NSLocalizedString("清理缓存", comment: "Cache cleared"), value: formatBytes(report.cacheBytesRemoved))
            }
        }
    }

    private var binaryCard: some View {
        SettingsSubCard(title: NSLocalizedString("应用二进制瘦身", comment: "Binary slimming")) {
            MetricRow(
                label: NSLocalizedString("扫描到通用二进制", comment: "Scanned universal binaries"),
                value: String(format: NSLocalizedString("%d 个", comment: "Count items"), report.binaryScannedFileCount)
            )
            MetricRow(
                label: NSLocalizedString("可精简文件", comment: "Slimmable files"),
                value: String(format: NSLocalizedString("%d 个", comment: "Count items"), report.binaryCandidateFileCount)
            )
            if report.binaryPotentialFreedBytes > 0 {
                MetricRow(
                    label: NSLocalizedString("预计可释放", comment: "Potential bytes to free"),
                    value: formatBytes(report.binaryPotentialFreedBytes)
                )
            }
            if report.binaryCleanupAttempted {
                MetricRow(
                    label: NSLocalizedString("已精简文件", comment: "Slimmed files"),
                    value: String(format: NSLocalizedString("%d 个", comment: "Count items"), report.binarySlimmedFileCount)
                )
                MetricRow(
                    label: NSLocalizedString("实际释放", comment: "Actually freed"),
                    value: formatBytes(report.binaryFreedBytes)
                )
            }
            if report.binaryRequiredAdmin {
                MetricRow(
                    label: NSLocalizedString("权限", comment: "Permission"),
                    value: NSLocalizedString("需要管理员授权", comment: "Need admin privileges")
                )
            }
        }
    }

    private var databaseCard: some View {
        SettingsSubCard(title: NSLocalizedString("数据库", comment: "Database")) {
            MetricRow(
                label: NSLocalizedString("执行优化", comment: "Optimize"),
                value: report.didOptimize
                    ? NSLocalizedString("已完成", comment: "Done")
                    : NSLocalizedString("未执行", comment: "Not run")
            )
            MetricRow(
                label: NSLocalizedString("WAL 压缩", comment: "WAL checkpoint"),
                value: report.didWalCheckpoint
                    ? NSLocalizedString("已完成", comment: "Done")
                    : NSLocalizedString("未执行", comment: "Not run")
            )
            MetricRow(
                label: NSLocalizedString("VACUUM", comment: "VACUUM"),
                value: report.didVacuum
                    ? NSLocalizedString("已完成", comment: "Done")
                    : NSLocalizedString("跳过", comment: "Skipped")
            )

            if report.dbBytesBefore > 0 {
                MetricRow(label: NSLocalizedString("DB 文件前", comment: "DB before"), value: formatBytes(report.dbBytesBefore))
                MetricRow(label: NSLocalizedString("DB 文件后", comment: "DB after"), value: formatBytes(report.dbBytesAfter))
            }
        }
    }

    private func snapshotCard(_ snapshot: StorageMaintenanceService.SnapshotMetadata) -> some View {
        SettingsSubCard(title: NSLocalizedString("撤回快照", comment: "Rollback snapshot")) {
            Text(NSLocalizedString("已生成可撤回快照，默认保留 5 分钟。期间你可以在「设置 → 存储」里点“撤回更改”。", comment: "Rollback snapshot notice"))
                .font(.subheadline)
                .foregroundColor(SettingsColors.textSecondary)

            MetricRow(label: NSLocalizedString("快照大小", comment: "Snapshot size"), value: formatBytes(snapshot.snapshotBytes))
            MetricRow(label: NSLocalizedString("自动删除", comment: "Auto delete"), value: formatDate(snapshot.expiresAt))
        }
    }

    private var warningsCard: some View {
        SettingsSubCard(title: NSLocalizedString("提示", comment: "Hints")) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(report.warnings, id: \.self) { line in
                    Text(String(format: NSLocalizedString("• %@", comment: "Bullet"), line))
                        .font(.subheadline)
                        .foregroundColor(SettingsColors.textSecondary)
                }
            }
        }
    }
}

// MARK: - Small building blocks

private struct MetricRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 13))
                .foregroundColor(SettingsColors.textSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(SettingsColors.textPrimary)
        }
    }
}

private struct SettingsSubCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SettingsColors.textSecondary)
                .textCase(.uppercase)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsColors.background)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

private func formatBytes(_ bytes: Int64) -> String {
    let f = ByteCountFormatter()
    f.allowedUnits = [.useKB, .useMB, .useGB]
    f.countStyle = .file
    return f.string(fromByteCount: bytes)
}

private func formatDuration(_ interval: TimeInterval) -> String {
    if interval < 1 {
        return NSLocalizedString("不足 1 秒", comment: "Less than 1 second")
    }
    if interval < 60 {
        return String(format: NSLocalizedString("%.1f 秒", comment: "Seconds"), interval)
    }
    let minutes = Int(interval) / 60
    let seconds = Int(interval) % 60
    return String(format: NSLocalizedString("%d 分 %d 秒", comment: "Minutes and seconds"), minutes, seconds)
}

private func formatDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter.string(from: date)
}
