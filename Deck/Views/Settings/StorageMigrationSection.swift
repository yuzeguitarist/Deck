// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

struct StorageMigrationSection: View {
    @State private var migrationStatuses: [String: MigrationStatus] = [:]
    @State private var scannedSources: Set<String> = []
    @State private var migrationTasks: [String: Task<Void, Never>] = [:]
    @State private var bulkMigrationTask: Task<Void, Never>?

    private let migrationSources: [MigrationSourceInfo] = [
        MigrationSourceInfo(
            id: "maccy",
            adapter: MaccyMigrationAdapter(),
            icon: "tray.and.arrow.down.fill",
            tint: SettingsColors.accent
        ),
        MigrationSourceInfo(
            id: "paste",
            adapter: PasteMigrationAdapter(),
            icon: "doc.on.clipboard",
            tint: SettingsColors.accent
        ),
        MigrationSourceInfo(
            id: "pastenow",
            adapter: PasteNowMigrationAdapter(),
            icon: "clipboard",
            tint: SettingsColors.accent
        ),
        MigrationSourceInfo(
            id: "flycut",
            adapter: FlycutMigrationAdapter(),
            icon: "scissors",
            tint: SettingsColors.accent
        ),
        MigrationSourceInfo(
            id: "pastebar",
            adapter: PasteBarMigrationAdapter(),
            icon: "square.stack.3d.up.fill",
            tint: SettingsColors.accent
        ),
        MigrationSourceInfo(
            id: "cliperx",
            adapter: CliperXMigrationAdapter(),
            icon: "arrow.down.document.fill",
            tint: SettingsColors.accent
        )
    ]

    var body: some View {
        SettingsSection(
            NSLocalizedString("迁移剪贴板记录", comment: "Welcome: title page migration"),
            subtitle: NSLocalizedString("自动检测已安装的剪贴板应用，并一键迁移历史记录。", comment: "Welcome: description page migration")
        ) {
            VStack(alignment: .leading, spacing: 0) {
                summaryCard
                if !visibleSources.isEmpty {
                    SettingsDivider()
                    sourceList
                }
                SettingsDivider()
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 10))
                        .foregroundStyle(SettingsColors.textTertiary)
                    Text(NSLocalizedString("仅读取本地数据库，不会修改原数据。", comment: "Welcome: migration safety note"))
                        .font(.system(size: SettingsMetrics.subtitleFontSize))
                        .foregroundStyle(SettingsColors.textTertiary)
                }
                .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                .padding(.vertical, 10)
            }
        }
        .onAppear {
            scanMigrationSources(force: true)
        }
    }

    private var sourceList: some View {
        VStack(spacing: 0) {
            ForEach(Array(visibleSources.enumerated()), id: \.element.id) { index, source in
                if index > 0 {
                    SettingsDivider()
                }
                migrationRow(for: source)
            }
        }
    }

    private var summaryCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(summaryTitle)
                    .font(.system(size: SettingsMetrics.titleFontSize))
                    .foregroundStyle(SettingsColors.textPrimary)
                Text(summarySubtitle)
                    .font(.system(size: SettingsMetrics.subtitleFontSize))
                    .foregroundStyle(SettingsColors.textSecondary)
            }

            Spacer()

            if hasImportableSources {
                Button(NSLocalizedString("一键迁移全部", comment: "Welcome: migration import all")) {
                    startBulkImport()
                }
                .buttonStyle(.bordered)
                .disabled(isMigrationBusy)
            }
        }
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
    }

    private func migrationRow(for source: MigrationSourceInfo) -> some View {
        let status = status(for: source)
        let action = actionConfig(for: status, source: source)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                MigrationSourceBrandIcon(
                    systemName: source.icon,
                    bundleImageName: MigrationSourceBrandImage.assetName(for: source.id),
                    brandFillScale: MigrationSourceBrandImage.brandFillScale(for: source.id),
                    containerSize: 44,
                    systemForeground: SettingsColors.textPrimary
                )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(source.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(SettingsColors.textPrimary)
                        statusBadge(for: status)
                    }

                    Text(statusTitle(for: status, appName: source.displayName))
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsColors.textSecondary)
                }

                Spacer()

                if let action {
                    Button(action.title) {
                        action.handler()
                    }
                    .buttonStyle(.bordered)
                    .disabled(!action.isEnabled || status.isBusy || isMigrationBusy)
                }
            }

            if let detail = statusDetail(for: status, appName: source.displayName) {
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(SettingsColors.textTertiary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showsProgress(status) {
                if let value = progressValue(status) {
                    ProgressView(value: value)
                        .controlSize(.mini)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
        }
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .padding(.vertical, 10)
    }

    private var visibleSources: [MigrationSourceInfo] {
        migrationSources.filter { status(for: $0).isDetected }
    }

    private var isMigrationBusy: Bool {
        migrationStatuses.values.contains { $0.isBusy }
    }

    private var summaryTitle: String {
        if isScanning {
            return NSLocalizedString("正在扫描可迁移来源…", comment: "Welcome: migration summary scanning")
        }

        if detectedSourceCount == 0 {
            return NSLocalizedString("未检测到可迁移来源", comment: "Welcome: migration summary not found")
        }

        if totalItemCount == 0 {
            return String(
                format: NSLocalizedString("已检测到 %d 个来源", comment: "Welcome: migration summary sources"),
                detectedSourceCount
            )
        }

        return String(
            format: NSLocalizedString("已发现 %d 个来源，可迁移 %d 条记录", comment: "Welcome: migration summary count"),
            detectedSourceCount,
            totalItemCount
        )
    }

    private var summarySubtitle: String {
        if detectedSourceCount > 0 && totalItemCount == 0 && !isScanning {
            return NSLocalizedString("暂无可迁移记录", comment: "Welcome: migration summary empty")
        }
        return NSLocalizedString("来源越多，迁移越完整。", comment: "Welcome: migration summary note")
    }

    private var detectedSourceCount: Int {
        visibleSources.count
    }

    private var totalItemCount: Int {
        visibleSources.compactMap { status(for: $0).summaryCount }.reduce(0, +)
    }

    private var hasImportableSources: Bool {
        visibleSources.contains {
            if case .ready(let count) = status(for: $0) {
                return count > 0
            }
            return false
        }
    }

    private var isScanning: Bool {
        migrationSources.contains { status(for: $0) == .scanning }
    }

    private func statusBadge(for status: MigrationStatus) -> some View {
        let text: String
        let color: Color
        switch status {
        case .ready(let count) where count > 0:
            text = NSLocalizedString("可迁移", comment: "Welcome: migration status ready")
            color = SettingsColors.accent
        case .success:
            text = NSLocalizedString("已完成", comment: "Welcome: migration status completed")
            color = .green
        case .failed:
            text = NSLocalizedString("失败", comment: "Welcome: migration status failed")
            color = .red
        case .scanning, .importing:
            text = NSLocalizedString("进行中", comment: "Welcome: migration status running")
            color = SettingsColors.textSecondary
        case .notFound:
            text = NSLocalizedString("未找到", comment: "Welcome: migration status not found")
            color = SettingsColors.textSecondary
        default:
            text = NSLocalizedString("未检测", comment: "Welcome: migration status idle")
            color = SettingsColors.textSecondary
        }

        return Text(text)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
    }

    private func statusTitle(for status: MigrationStatus, appName: String) -> String {
        switch status {
        case .idle:
            return String(format: NSLocalizedString("等待扫描 %@ 数据…", comment: "Welcome: migration idle"), appName)
        case .scanning:
            return String(format: NSLocalizedString("正在扫描 %@ 数据…", comment: "Welcome: migration scanning"), appName)
        case .notFound:
            return String(format: NSLocalizedString("未检测到 %@ 数据", comment: "Welcome: migration not found"), appName)
        case .ready(let count):
            if count > 0 {
                return String(format: NSLocalizedString("发现 %d 条记录", comment: "Welcome: migration ready count"), count)
            }
            return NSLocalizedString("暂无可迁移记录", comment: "Welcome: migration no records")
        case .importing(let progress):
            if progress.total > 0 {
                return String(format: NSLocalizedString("正在导入：%d / %d", comment: "Welcome: migration importing"), progress.imported, progress.total)
            }
            return NSLocalizedString("正在导入…", comment: "Welcome: migration importing unknown")
        case .success(let count):
            return String(format: NSLocalizedString("已成功导入 %d 条记录", comment: "Welcome: migration success count"), count)
        case .failed:
            return NSLocalizedString("迁移失败", comment: "Welcome: migration failed")
        }
    }

    private func statusDetail(for status: MigrationStatus, appName: String) -> String? {
        switch status {
        case .notFound:
            return String(format: NSLocalizedString("请确认 %@ 已安装并存在历史记录。", comment: "Welcome: migration not found detail"), appName)
        case .failed(let message):
            return message
        case .success(let count) where count > 0:
            return NSLocalizedString("导入记录保留原始时间，可能在列表下方，可搜索或滚动查看。", comment: "Welcome: migration success detail")
        default:
            return nil
        }
    }

    private func showsProgress(_ status: MigrationStatus) -> Bool {
        switch status {
        case .scanning, .importing:
            return true
        default:
            return false
        }
    }

    private func progressValue(_ status: MigrationStatus) -> Double? {
        switch status {
        case .importing(let progress):
            return progress.total > 0 ? progress.fraction : nil
        default:
            return nil
        }
    }

    private func actionConfig(
        for status: MigrationStatus,
        source: MigrationSourceInfo
    ) -> (title: String, isEnabled: Bool, handler: () -> Void)? {
        switch status {
        case .ready(let count) where count > 0:
            return (
                title: NSLocalizedString("一键迁移", comment: "Welcome: migration import button"),
                isEnabled: true,
                handler: { startImport(for: source) }
            )
        case .ready:
            return (
                title: NSLocalizedString("重新扫描", comment: "Welcome: migration rescan button"),
                isEnabled: true,
                handler: { scanMigration(source: source, force: true) }
            )
        case .notFound, .failed:
            return (
                title: NSLocalizedString("重新扫描", comment: "Welcome: migration rescan button"),
                isEnabled: true,
                handler: { scanMigration(source: source, force: true) }
            )
        default:
            return nil
        }
    }

    private func status(for source: MigrationSourceInfo) -> MigrationStatus {
        migrationStatuses[source.id] ?? .idle
    }

    private func setStatus(_ status: MigrationStatus, for source: MigrationSourceInfo) {
        migrationStatuses[source.id] = status
    }

    private func scanMigrationSources(force: Bool = false) {
        for source in migrationSources {
            scanMigration(source: source, force: force)
        }
    }

    private func scanMigration(source: MigrationSourceInfo, force: Bool = false) {
        guard force || !scannedSources.contains(source.id) else { return }
        scannedSources.insert(source.id)
        setStatus(.scanning, for: source)
        migrationTasks[source.id]?.cancel()

        migrationTasks[source.id] = Task {
            guard source.adapter.storageURL() != nil else {
                await MainActor.run { setStatus(.notFound, for: source) }
                return
            }

            do {
                let count = try await source.adapter.scanItemCount()
                await MainActor.run {
                    setStatus(.ready(count: count), for: source)
                }
            } catch {
                await MainActor.run {
                    setStatus(.failed(message: migrationErrorMessage(error, appName: source.displayName)), for: source)
                }
            }
        }
    }

    private func startImport(for source: MigrationSourceInfo) {
        migrationTasks[source.id]?.cancel()

        let estimatedTotal: Int
        if case .ready(let count) = status(for: source) {
            estimatedTotal = count
        } else {
            estimatedTotal = 0
        }
        setStatus(.importing(progress: ClipboardMigrationProgress(imported: 0, total: estimatedTotal)), for: source)

        migrationTasks[source.id] = Task {
            do {
                let authReason = String(
                    format: NSLocalizedString("验证身份以导入 %@ 数据", comment: "Migration auth reason"),
                    source.displayName
                )
                let imported = try await importItems(from: source.adapter, authenticationReason: authReason) { progress in
                    Task { @MainActor in
                        setStatus(.importing(progress: progress), for: source)
                    }
                }
                await MainActor.run {
                    setStatus(.success(count: imported), for: source)
                }
            } catch {
                await MainActor.run {
                    setStatus(.failed(message: migrationErrorMessage(error, appName: source.displayName)), for: source)
                }
            }
        }
    }

    private func startBulkImport() {
        bulkMigrationTask?.cancel()

        let readySources = visibleSources.filter {
            if case .ready(let count) = status(for: $0) {
                return count > 0
            }
            return false
        }
        guard !readySources.isEmpty else { return }

        bulkMigrationTask = Task {
            for source in readySources {
                if Task.isCancelled { break }
                let estimatedTotal: Int
                if case .ready(let count) = status(for: source) {
                    estimatedTotal = count
                } else {
                    estimatedTotal = 0
                }
                await MainActor.run {
                    setStatus(.importing(progress: ClipboardMigrationProgress(imported: 0, total: estimatedTotal)), for: source)
                }

                do {
                    let authReason = String(
                        format: NSLocalizedString("验证身份以导入 %@ 数据", comment: "Migration auth reason"),
                        source.displayName
                    )
                    let imported = try await importItems(from: source.adapter, authenticationReason: authReason) { progress in
                        Task { @MainActor in
                            setStatus(.importing(progress: progress), for: source)
                        }
                    }
                    await MainActor.run {
                        setStatus(.success(count: imported), for: source)
                    }
                } catch {
                    await MainActor.run {
                        setStatus(.failed(message: migrationErrorMessage(error, appName: source.displayName)), for: source)
                    }
                }
            }
        }
    }

    private func importItems(
        from adapter: ClipboardMigrationAdapter,
        authenticationReason: String,
        progress: @escaping (ClipboardMigrationProgress) -> Void
    ) async throws -> Int {
        if let maccy = adapter as? MaccyMigrationAdapter {
            return try await maccy.importItems(authenticationReason: authenticationReason, progress: progress)
        }
        if let cliperX = adapter as? CliperXMigrationAdapter {
            return try await cliperX.importItems(authenticationReason: authenticationReason, progress: progress)
        }
        return try await adapter.importItems(progress: progress)
    }

    private func migrationErrorMessage(_ error: Error, appName: String) -> String {
        if let migrationError = error as? MigrationError {
            switch migrationError {
            case .sourceNotFound:
                return String(format: NSLocalizedString("未找到 %@ 数据库", comment: "Welcome: migration error not found"), appName)
            case .authenticationFailed:
                return NSLocalizedString("身份验证失败", comment: "Welcome: migration error auth failed")
            case .schemaUnsupported:
                return String(format: NSLocalizedString("%@ 数据库结构不支持迁移", comment: "Welcome: migration error schema"), appName)
            case .openFailed(let message):
                return String(format: NSLocalizedString("无法打开 %@ 数据库：%@", comment: "Welcome: migration error open"), appName, message)
            case .queryFailed(let message):
                return String(format: NSLocalizedString("读取 %@ 数据失败：%@", comment: "Welcome: migration error query"), appName, message)
            }
        }
        return error.localizedDescription
    }
}

private enum MigrationStatus: Equatable {
    case idle
    case scanning
    case notFound
    case ready(count: Int)
    case importing(progress: ClipboardMigrationProgress)
    case success(count: Int)
    case failed(message: String)

    var isBusy: Bool {
        switch self {
        case .scanning, .importing:
            return true
        default:
            return false
        }
    }

    var summaryCount: Int? {
        switch self {
        case .ready(let count):
            return count
        case .success(let count):
            return count
        default:
            return nil
        }
    }

    var isDetected: Bool {
        switch self {
        case .ready, .importing, .success, .failed:
            return true
        default:
            return false
        }
    }
}

private struct MigrationSourceInfo: Identifiable {
    let id: String
    let adapter: ClipboardMigrationAdapter
    let icon: String
    let tint: Color

    var displayName: String {
        switch id {
        case "maccy":
            return localizedName(
                key: "Migration.Source.Maccy",
                fallback: adapter.displayName,
                comment: "Migration source name: Maccy"
            )
        case "paste":
            return localizedName(
                key: "Migration.Source.Paste",
                fallback: adapter.displayName,
                comment: "Migration source name: Paste"
            )
        case "flycut":
            return localizedName(
                key: "Migration.Source.Flycut",
                fallback: adapter.displayName,
                comment: "Migration source name: Flycut"
            )
        case "pastebar":
            return localizedName(
                key: "Migration.Source.PasteBar",
                fallback: adapter.displayName,
                comment: "Migration source name: PasteBar"
            )
        case "cliperx":
            return localizedName(
                key: "Migration.Source.CliperX",
                fallback: adapter.displayName,
                comment: "Migration source name: CliperX"
            )
        default:
            return adapter.displayName
        }
    }

    private func localizedName(key: String, fallback: String, comment: String) -> String {
        let localized = NSLocalizedString(key, comment: comment)
        return localized == key ? fallback : localized
    }
}
