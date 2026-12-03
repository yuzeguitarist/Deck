// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

// MARK: - Storage Settings

struct StorageSettingsView: View {
    enum StorageMigrationError: LocalizedError {
        case accessDenied(String)
        case createDirectoryFailed(Error)
        case sourceDatabaseMissing(String)
        case walCheckpointFailed
        case migrationFailed(Error)

        var errorDescription: String? {
            switch self {
            case .accessDenied(let path):
                return String(
                    format: NSLocalizedString("无法访问所选文件夹：%@", comment: "Storage access denied"),
                    path
                )
            case .createDirectoryFailed(let error):
                return String(
                    format: NSLocalizedString("创建新存储目录失败：%@", comment: "Storage directory creation failed"),
                    error.localizedDescription
                )
            case .sourceDatabaseMissing(let path):
                return String(
                    format: NSLocalizedString("源数据库不存在：%@", comment: "Source database missing"),
                    path
                )
            case .walCheckpointFailed:
                return NSLocalizedString("数据库整理失败，已取消迁移以避免数据不一致。", comment: "WAL checkpoint failed")
            case .migrationFailed(let error):
                return String(
                    format: NSLocalizedString("迁移数据失败：%@", comment: "Storage migration failed"),
                    error.localizedDescription
                )
            }
        }
    }

    @State var useCustomStorage = DeckUserDefaults.useCustomStorage
    @State var customPath = DeckUserDefaults.customStoragePath ?? ""
    @State var storageSize: String = NSLocalizedString("计算中...", comment: "Calculating storage size")
    @State var itemCount: Int = 0
    @State var databaseAutoBackupEnabled = DeckUserDefaults.databaseAutoBackupEnabled
    @State var recoveryBackupFileExists = false
    @State var historyRetention = DeckUserDefaults.historyRetentionDays
    @State var storageInfoTask: Task<Void, Never>?
    @State var lastStorageRefreshUptime: TimeInterval = 0

    @State var isMaintenanceRunning = false
    @State var maintenanceReport: StorageMaintenanceService.Report?
    @State var showMaintenanceReport = false
    @State var activeMaintenanceSnapshot: StorageMaintenanceService.SnapshotMetadata?
    @State var maintenanceSnapshotExpiryTask: Task<Void, Never>?

    var isSecurityEnabled: Bool {
        DeckUserDefaults.securityModeEnabled
    }

    var canRestoreDatabaseFromRecoveryBackup: Bool {
        databaseAutoBackupEnabled && recoveryBackupFileExists
    }

    let storageRefreshMinInterval: TimeInterval = 1.0

    func applyStorageSelection(useCustomStorage: Bool, customPath: String?, bookmark: Data?) {
        DeckUserDefaults.useCustomStorage = useCustomStorage
        DeckUserDefaults.customStoragePath = customPath
        DeckUserDefaults.storageBookmark = bookmark
        self.useCustomStorage = useCustomStorage
        self.customPath = customPath ?? ""
    }

    func showStorageMigrationError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("切换存储位置失败", comment: "Storage migration failed title")
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("确定", comment: "OK"))
        alert.runModal()
    }

    func beginScopedAccess(to url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else {
            throw StorageMigrationError.accessDenied(url.path)
        }
    }

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsCard {
                    SettingsSection(NSLocalizedString("存储信息", comment: "Settings section: Storage Info")) {
                        SettingsRow(icon: "doc.on.doc", iconColor: .blue, title: NSLocalizedString("剪贴板条目", comment: "Clipboard items")) {
                            Text(String(format: NSLocalizedString("%d 条", comment: "Item count"), itemCount))
                                .font(.system(size: 14))
                                .foregroundStyle(SettingsColors.textSecondary)
                        }

                        SettingsRow(icon: "internaldrive", iconColor: .purple, title: NSLocalizedString("占用空间", comment: "Storage used")) {
                            Text(storageSize)
                                .font(.system(size: 14))
                                .foregroundStyle(SettingsColors.textSecondary)
                        }

                        if !isSecurityEnabled {
                            SettingsRow(icon: "folder", iconColor: .orange, title: NSLocalizedString("存储位置", comment: "Storage location"), subtitle: currentStoragePath, showDivider: false) {
                                Button(NSLocalizedString("打开", comment: "Open")) {
                                    openStorageFolder()
                                }
                            }
                        } else {
                            SettingsRow(icon: "lock.fill", iconColor: .orange, title: NSLocalizedString("存储位置已隐藏", comment: "Storage location hidden"), subtitle: NSLocalizedString("安全模式已启用", comment: "Security mode enabled"), showDivider: false) {
                                EmptyView()
                            }
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("历史保留", comment: "Settings section: History Retention")) {
                        SettingsPickerRow(
                            icon: "clock.arrow.circlepath",
                            iconColor: .teal,
                            title: NSLocalizedString("保留时长", comment: "Retention period"),
                            selection: $historyRetention,
                            options: HistoryRetention.allCases.map { ($0.rawValue, $0.displayName) },
                            showDivider: false
                        )
                        .onChange(of: historyRetention) { _, newValue in
                            DeckUserDefaults.historyRetentionDays = newValue
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("整理与自检", comment: "Settings section: Maintenance")) {
                        VStack(alignment: .leading, spacing: 0) {
                            SettingsRow(
                                title: NSLocalizedString("一键整理", comment: "Run maintenance"),
                                subtitle: isMaintenanceRunning
                                    ? NSLocalizedString("正在整理，请稍候…", comment: "Maintenance running")
                                    : NSLocalizedString("清理过期/失效记录并优化数据库", comment: "Maintenance summary"),
                                showDivider: true
                            ) {
                                if isMaintenanceRunning {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                            .controlSize(.mini)
                                        Text(NSLocalizedString("整理中", comment: "Maintaining"))
                                            .font(.system(size: 13))
                                            .foregroundStyle(.secondary)
                                    }
                                } else {
                                    Button(NSLocalizedString("立即整理", comment: "Run now")) {
                                        startMaintenance()
                                    }
                                }
                            }

                            VStack(alignment: .leading, spacing: 7) {
                                maintenanceStep("clock.badge.xmark", NSLocalizedString("按保留时长清理过期记录", comment: "Maintenance step: clean expired records"))
                                maintenanceStep("trash", NSLocalizedString("移除丢失的文件条目与损坏数据", comment: "Maintenance step: remove missing files"))
                                maintenanceStep("arrow.3.trianglepath", NSLocalizedString("回收孤儿数据，清理缓存并优化数据库", comment: "Maintenance step: reclaim orphans and optimize"))
                                maintenanceStep("clock.arrow.circlepath", NSLocalizedString("完成后保留 5 分钟撤回快照", comment: "Maintenance note: snapshot kept for 5 minutes"))
                            }
                            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                            .padding(.vertical, 12)

                            if let snapshot = activeMaintenanceSnapshot {
                                SettingsDivider()
                                SettingsRow(
                                    title: NSLocalizedString("撤回上次整理", comment: "Undo maintenance"),
                                    subtitle: snapshotExpirySubtitle(snapshot),
                                    showDivider: false
                                ) {
                                    Button(NSLocalizedString("撤回", comment: "Undo")) {
                                        undoMaintenance()
                                    }
                                    .disabled(isMaintenanceRunning)
                                }
                            }
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("存储位置", comment: "Settings section: Storage Location")) {
                        SettingsToggleRow(
                            icon: "externaldrive",
                            iconColor: .green,
                            title: NSLocalizedString("使用自定义存储位置", comment: "Use custom storage location"),
                            subtitle: NSLocalizedString("将数据存储到外置磁盘或云同步文件夹", comment: "Custom storage subtitle"),
                            isOn: $useCustomStorage,
                            showDivider: useCustomStorage
                        )
                        .onChange(of: useCustomStorage) { _, newValue in
                            if !newValue {
                                let oldStoragePath = DeckDataStore.shared.getStoragePath()
                                let defaultPath = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path
                                    ?? NSHomeDirectory()
                                let newStoragePath = (defaultPath as NSString).appendingPathComponent("Deck")
                                do {
                                    try migrateDatabase(from: oldStoragePath, to: newStoragePath, forceOverwrite: true)
                                    applyStorageSelection(useCustomStorage: false, customPath: nil, bookmark: nil)
                                    DeckDataStore.shared.reinitializeStorage()
                                    refreshStorageInfo(force: true)
                                } catch {
                                    useCustomStorage = true
                                    showStorageMigrationError(error)
                                }
                            }
                        }

                        if useCustomStorage {
                            SettingsRow(icon: "folder.badge.gearshape", iconColor: .teal, title: customPath.isEmpty ? NSLocalizedString("未选择路径", comment: "No path selected") : NSLocalizedString("当前路径", comment: "Current path"), subtitle: customPath.isEmpty ? nil : customPath, showDivider: false) {
                                Button(NSLocalizedString("选择...", comment: "Select")) {
                                    selectFolder()
                                }
                            }
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("数据库自救备份", comment: "Settings section: Recovery backup")) {
                        SettingsToggleRow(
                            icon: "arrow.triangle.2.circlepath",
                            iconColor: .orange,
                            title: NSLocalizedString("自动维护恢复备份", comment: "Auto recovery backup"),
                            subtitle: NSLocalizedString("用于数据库损坏时自救（非导出备份）", comment: "Recovery backup subtitle"),
                            isOn: $databaseAutoBackupEnabled
                        )
                        .onChange(of: databaseAutoBackupEnabled) { _, newValue in
                            DeckUserDefaults.databaseAutoBackupEnabled = newValue
                            if !newValue {
                                DeckSQLManager.shared.deleteDatabaseRecoveryBackup()
                            }
                            refreshRecoveryBackupAvailability()
                            refreshStorageInfo(force: true)
                        }

                        SettingsButtonRow(
                            icon: "arrow.clockwise.circle",
                            iconColor: .blue,
                            title: NSLocalizedString("立即生成恢复备份", comment: "Create recovery backup now"),
                            subtitle: NSLocalizedString("需要时可手动更新", comment: "Manual recovery backup subtitle"),
                            buttonTitle: NSLocalizedString("立即备份", comment: "Backup now")
                        ) {
                            DeckSQLManager.shared.createDatabaseRecoveryBackupNow(synchronous: true)
                            refreshRecoveryBackupAvailability()
                            refreshStorageInfo(force: true)
                        }
                        .disabled(!databaseAutoBackupEnabled)

                        SettingsButtonRow(
                            icon: "arrow.uturn.backward.circle",
                            iconColor: .orange,
                            title: NSLocalizedString("立即从恢复备份还原数据库", comment: "Restore database from recovery backup now"),
                            subtitle: NSLocalizedString("会用恢复备份覆盖当前数据库", comment: "Restore database from recovery backup subtitle"),
                            buttonTitle: NSLocalizedString("立即恢复", comment: "Restore now")
                        ) {
                            restoreDatabaseFromRecoveryBackupNow()
                        }
                        .disabled(!canRestoreDatabaseFromRecoveryBackup)

                        SettingsHintRow(
                            NSLocalizedString("关闭后会删除恢复备份文件", comment: "Recovery backup hint"),
                            showDivider: false
                        )
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("数据管理", comment: "Settings section: Data Management")) {
                        SettingsButtonRow(
                            icon: "square.and.arrow.up",
                            iconColor: .blue,
                            title: NSLocalizedString("导出剪贴板历史", comment: "Export clipboard history"),
                            subtitle: NSLocalizedString("导出为备份文件", comment: "Export as backup"),
                            buttonTitle: NSLocalizedString("导出", comment: "Export")
                        ) {
                            DataExportService.shared.showExportPanel()
                        }

                        SettingsButtonRow(
                            icon: "square.and.arrow.down",
                            iconColor: .green,
                            title: NSLocalizedString("导入剪贴板历史", comment: "Import clipboard history"),
                            subtitle: NSLocalizedString("从备份文件恢复", comment: "Restore from backup"),
                            buttonTitle: NSLocalizedString("导入", comment: "Import")
                        ) {
                            DataExportService.shared.showImportPanel()
                        }

                        SettingsButtonRow(
                            icon: "trash",
                            iconColor: .red,
                            title: NSLocalizedString("清除所有数据", comment: "Clear all data"),
                            subtitle: NSLocalizedString("删除全部剪贴板历史", comment: "Delete all clipboard history"),
                            buttonTitle: NSLocalizedString("清除", comment: "Clear"),
                            buttonStyle: .destructive,
                            showDivider: false
                        ) {
                            clearAllData()
                        }
                    }
                }

                StorageMigrationSection()

                SettingsCard {
                    SettingsInfoContent(
                        icon: "info.circle",
                        iconColor: SettingsColors.textSecondary,
                        title: NSLocalizedString("提示", comment: "Tips"),
                        items: [
                            NSLocalizedString("选择新存储位置后，现有数据会自动复制到新位置", comment: "Storage tip 1"),
                            NSLocalizedString("原始数据会保留，测试无误后可手动删除", comment: "Storage tip 2")
                        ]
                    )
                }
            }
        }
        .onAppear {
            refreshStorageInfo()
            Task { await loadActiveMaintenanceSnapshot() }
        }
        .onDisappear {
            maintenanceSnapshotExpiryTask?.cancel()
            storageInfoTask?.cancel()
            storageInfoTask = nil
        }
        .sheet(isPresented: $showMaintenanceReport) {
            if let report = maintenanceReport {
                StorageMaintenanceReportSheet(report: report) {
                    showMaintenanceReport = false
                }
            }
        }
    }

    
    var currentStoragePath: String {
        if useCustomStorage, !customPath.isEmpty {
            return customPath
        }
        return DeckDataStore.shared.getStoragePath()
    }
}
