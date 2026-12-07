// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

enum MigrationStatus: Equatable {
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

    var isScanSettled: Bool {
        switch self {
        case .idle, .scanning:
            return false
        default:
            return true
        }
    }

    var hasImportableContent: Bool {
        switch self {
        case .ready(let count):
            return count > 0
        case .importing(let progress):
            return progress.total > 0 || progress.imported > 0
        case .success(let count):
            return count > 0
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

struct MigrationSourceInfo: Identifiable {
    let id: String
    let adapter: ClipboardMigrationAdapter
    let icon: String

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

struct WelcomeMigrationPageView: View {
    let page: WelcomePage
    let sources: [MigrationSourceInfo]
    let statusProvider: (MigrationSourceInfo) -> MigrationStatus
    let onImport: (MigrationSourceInfo) -> Void
    let onRescan: (MigrationSourceInfo) -> Void
    let onImportAll: () -> Void
    let isBusy: Bool

    private static let fgColor = Color(light: "000000", dark: "FFFFFF")
    private static let secondaryFg = Color(light: "555555", dark: "AAAAAA")
    private static let tertiaryFg = Color(light: "999999", dark: "777777")
    private static let surfaceBg = Color(light: "F5F5F5", dark: "2A2A2A")
    private static let dividerColor = Color(light: "E0E0E0", dark: "404040")
    private static let buttonBg = Color(light: "000000", dark: "FFFFFF")
    private static let buttonFg = Color(light: "FFFFFF", dark: "000000")

    private var visibleSources: [MigrationSourceInfo] {
        sources.filter { statusProvider($0).isDetected }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(page.title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Self.fgColor)
                .padding(.bottom, 6)

            Text(page.description)
                .font(.system(size: 13))
                .foregroundStyle(Self.secondaryFg)
                .lineSpacing(3)
                .padding(.bottom, 12)

            VStack(spacing: 10) {
                summaryCard
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 8) {
                        ForEach(visibleSources) { source in
                            migrationRow(for: source)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: .infinity)
                .layoutPriority(1)

                Text(NSLocalizedString("仅读取本地数据库，不会修改原数据。", comment: "Welcome: migration safety note"))
                    .font(.system(size: 9))
                    .foregroundStyle(Self.tertiaryFg)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 60)
        .padding(.bottom, 8)
    }

    private var summaryCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(summaryTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Self.fgColor)

                Text(summarySubtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(Self.tertiaryFg)
            }

            Spacer()

            if hasImportableSources {
                Button(NSLocalizedString("一键迁移全部", comment: "Welcome: migration import all")) {
                    onImportAll()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Self.buttonFg)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Self.buttonBg)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .disabled(isBusy)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Self.surfaceBg)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func migrationRow(for source: MigrationSourceInfo) -> some View {
        let status = statusProvider(source)
        let action = actionConfig(for: status, source: source)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                MigrationSourceBrandIcon(
                    systemName: source.icon,
                    bundleImageName: MigrationSourceBrandImage.assetName(for: source.id),
                    brandFillScale: MigrationSourceBrandImage.brandFillScale(for: source.id),
                    containerSize: 40,
                    systemForeground: Self.fgColor.opacity(0.85)
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(source.displayName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Self.fgColor)
                        statusBadge(for: status)
                    }

                    Text(statusTitle(for: status, appName: source.displayName))
                        .font(.system(size: 10))
                        .foregroundStyle(Self.secondaryFg)
                }

                Spacer()

                if let action {
                    Button(action.title) {
                        action.handler()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Self.buttonFg)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Self.buttonBg)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .disabled(!action.isEnabled || status.isBusy || isBusy)
                }
            }

            if let detail = statusDetail(for: status, appName: source.displayName) {
                Text(detail)
                    .font(.system(size: 9))
                    .foregroundStyle(Self.tertiaryFg)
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
        .padding(10)
        .background(Self.surfaceBg.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Self.dividerColor, lineWidth: 1)
        )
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
        sources.filter { statusProvider($0).isDetected }.count
    }

    private var totalItemCount: Int {
        sources.compactMap { statusProvider($0).summaryCount }.reduce(0, +)
    }

    private var hasImportableSources: Bool {
        sources.contains {
            if case .ready(let count) = statusProvider($0) {
                return count > 0
            }
            return false
        }
    }

    private var isScanning: Bool {
        sources.contains { statusProvider($0) == .scanning }
    }

    private func statusBadge(for status: MigrationStatus) -> some View {
        let text: String
        let color: Color
        switch status {
        case .ready(let count) where count > 0:
            text = NSLocalizedString("可迁移", comment: "Welcome: migration status ready")
            color = Self.fgColor
        case .success:
            text = NSLocalizedString("已完成", comment: "Welcome: migration status completed")
            color = Self.fgColor
        case .failed:
            text = NSLocalizedString("失败", comment: "Welcome: migration status failed")
            color = Self.fgColor
        case .scanning, .importing:
            text = NSLocalizedString("进行中", comment: "Welcome: migration status running")
            color = Self.secondaryFg
        case .notFound:
            text = NSLocalizedString("未找到", comment: "Welcome: migration status not found")
            color = Self.secondaryFg
        default:
            text = NSLocalizedString("未检测", comment: "Welcome: migration status idle")
            color = Self.tertiaryFg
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

    private func actionConfig(for status: MigrationStatus, source: MigrationSourceInfo)
        -> (title: String, isEnabled: Bool, handler: () -> Void)? {
        switch status {
        case .ready(let count) where count > 0:
            return (
                title: NSLocalizedString("一键迁移", comment: "Welcome: migration import button"),
                isEnabled: true,
                handler: { onImport(source) }
            )
        case .ready:
            return (
                title: NSLocalizedString("重新扫描", comment: "Welcome: migration rescan button"),
                isEnabled: true,
                handler: { onRescan(source) }
            )
        case .notFound, .failed:
            return (
                title: NSLocalizedString("重新扫描", comment: "Welcome: migration rescan button"),
                isEnabled: true,
                handler: { onRescan(source) }
            )
        default:
            return nil
        }
    }
}
