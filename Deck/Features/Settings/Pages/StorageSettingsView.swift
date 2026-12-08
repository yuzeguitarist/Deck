// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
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
    @State var storageSize: String = NSLocalizedString("正在计算…", comment: "Calculating storage size")
    @State var itemCount: Int = 0
    @State var databaseAutoBackupEnabled = DeckUserDefaults.databaseAutoBackupEnabled
    @State var recoveryBackupFileExists = false
    @State var historyRetention = DeckUserDefaults.historyRetentionDays
    @State var storageInfoTask: Task<Void, Never>?
    @State var lastStorageRefreshUptime: TimeInterval = 0

    @State var isMaintenanceRunning = false
    @State var maintenanceReport: StorageMaintenanceService.Report?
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
        alert.messageText = NSLocalizedString("无法更改存储位置", comment: "Storage migration failed title")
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
        SettingsPage {
            SettingsSection(NSLocalizedString("存储信息", comment: "Settings section: Storage Info")) {
                SettingsValueRow(
                    title: NSLocalizedString("剪贴板记录", comment: "Clipboard items"),
                    value: String.localizedStringWithFormat(NSLocalizedString("%d 条", comment: "Item count"), itemCount)
                )
                SettingsValueRow(title: NSLocalizedString("已用空间", comment: "Storage used"), value: storageSize)
                SettingsLinkRow(
                    title: NSLocalizedString("统计", comment: "Statistics title"),
                    subtitle: NSLocalizedString("复制数量、内容类型和常用 App", comment: "Storage: what the statistics page shows"),
                    showDivider: false
                ) {
                    SettingsNavigationState.shared.push(.statistics)
                }
            }

            locationSection

            SettingsSection(NSLocalizedString("历史记录", comment: "Settings section: History Retention")) {
                SettingsPickerRow(
                    title: NSLocalizedString("保留时间", comment: "Retention period"),
                    selection: $historyRetention,
                    options: HistoryRetention.allCases.map { ($0.rawValue, $0.displayName) },
                    showDivider: false
                )
                .onChange(of: historyRetention) { _, newValue in
                    DeckUserDefaults.historyRetentionDays = newValue
                }
            }

            SettingsSection(NSLocalizedString("维护", comment: "Settings section: Maintenance")) {
                SettingsRow(
                    title: NSLocalizedString("优化存储空间", comment: "Run maintenance"),
                    subtitle: maintenanceSubtitle,
                    showDivider: activeMaintenanceSnapshot != nil
                ) {
                    if isMaintenanceRunning {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button(NSLocalizedString("优化", comment: "Run now")) {
                            startMaintenance()
                        }
                        .buttonStyle(SettingsButtonStyle())
                    }
                }

                if let snapshot = activeMaintenanceSnapshot {
                    SettingsRow(
                        title: NSLocalizedString("撤销上次优化", comment: "Undo maintenance"),
                        subtitle: snapshotExpirySubtitle(snapshot),
                        showDivider: false
                    ) {
                        Button(NSLocalizedString("撤销", comment: "Undo")) {
                            undoMaintenance()
                        }
                        .buttonStyle(SettingsButtonStyle())
                        .disabled(isMaintenanceRunning)
                    }
                }
            }

            SettingsSection(
                NSLocalizedString("恢复备份", comment: "Settings section: Recovery backup"),
                footer: NSLocalizedString("关闭自动备份时，现有的恢复备份会删除。", comment: "Recovery backup hint")
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("自动备份", comment: "Auto recovery backup"),
                    subtitle: NSLocalizedString("如果数据库损坏，你可以从备份恢复", comment: "Recovery backup subtitle"),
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
                    title: NSLocalizedString("更新备份", comment: "Create recovery backup now"),
                    subtitle: NSLocalizedString("备份当前数据库", comment: "Manual recovery backup subtitle"),
                    buttonTitle: NSLocalizedString("立即备份", comment: "Backup now")
                ) {
                    DeckSQLManager.shared.createDatabaseRecoveryBackupNow(synchronous: true)
                    refreshRecoveryBackupAvailability()
                    refreshStorageInfo(force: true)
                }
                .disabled(!databaseAutoBackupEnabled)

                SettingsButtonRow(
                    title: NSLocalizedString("从备份恢复", comment: "Restore database from recovery backup now"),
                    subtitle: NSLocalizedString("将当前数据库替换为备份", comment: "Restore database from recovery backup subtitle"),
                    buttonTitle: NSLocalizedString("恢复…", comment: "Restore now"),
                    showDivider: false
                ) {
                    restoreDatabaseFromRecoveryBackupNow()
                }
                .disabled(!canRestoreDatabaseFromRecoveryBackup)
            }

            SettingsSection(NSLocalizedString("数据管理", comment: "Settings section: Data Management")) {
                SettingsButtonRow(
                    title: NSLocalizedString("导出剪贴板历史", comment: "Export clipboard history"),
                    subtitle: NSLocalizedString("导出为备份文件", comment: "Export as backup"),
                    buttonTitle: NSLocalizedString("导出", comment: "Export")
                ) {
                    DataExportService.shared.showExportPanel()
                }

                SettingsButtonRow(
                    title: NSLocalizedString("导入剪贴板历史", comment: "Import clipboard history"),
                    subtitle: NSLocalizedString("从备份文件恢复", comment: "Restore from backup"),
                    buttonTitle: NSLocalizedString("导入", comment: "Import")
                ) {
                    DataExportService.shared.showImportPanel()
                }

                SettingsLinkRow(
                    title: NSLocalizedString("从其他 App 导入", comment: "Import the history of other clipboard apps"),
                    subtitle: ClipboardMigration.shared.sourceNames
                ) {
                    SettingsNavigationState.shared.push(.clipboardMigration)
                }

                SettingsButtonRow(
                    title: NSLocalizedString("清除所有数据", comment: "Clear all data"),
                    subtitle: NSLocalizedString("删除全部剪贴板历史", comment: "Delete all clipboard history"),
                    buttonTitle: NSLocalizedString("清除", comment: "Clear"),
                    role: .destructive,
                    showDivider: false
                ) {
                    clearAllData()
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
    }

    /// Where the data is, and moving it to a folder of the person's choice.
    private var locationSection: some View {
        SettingsSection(
            NSLocalizedString("存储位置", comment: "Settings section: Storage Location"),
            footer: NSLocalizedString("更改位置时，现有数据会复制到新位置。", comment: "Storage tip 1")
                + "\n" + NSLocalizedString("原位置的数据会保留。", comment: "Storage tip 2")
        ) {
            if isSecurityEnabled {
                SettingsRow(
                    title: NSLocalizedString("存储位置已隐藏", comment: "Storage location hidden"),
                    subtitle: NSLocalizedString("安全模式已启用", comment: "Security mode enabled")
                )
            } else {
                SettingsRow(
                    title: NSLocalizedString("当前位置", comment: "Storage: folder in use"),
                    subtitle: currentStoragePath
                ) {
                    Button(NSLocalizedString("打开", comment: "Open")) {
                        openStorageFolder()
                    }
                    .buttonStyle(SettingsButtonStyle())
                }
            }

            SettingsToggleRow(
                title: NSLocalizedString("使用自定义存储位置", comment: "Use custom storage location"),
                subtitle: NSLocalizedString("使用外置磁盘或云同步文件夹", comment: "Custom storage subtitle"),
                isOn: $useCustomStorage,
                showDivider: useCustomStorage
            )
            .onChange(of: useCustomStorage) { _, newValue in
                // Turning the switch on only asks for a folder; nothing moves until one is chosen.
                if !newValue, DeckUserDefaults.useCustomStorage {
                    switchBackToDefaultStorage()
                }
            }

            if useCustomStorage {
                SettingsButtonRow(
                    title: NSLocalizedString("自定义文件夹", comment: "Storage: custom folder"),
                    subtitle: customPath.isEmpty ? NSLocalizedString("未选择文件夹", comment: "No path selected") : nil,
                    buttonTitle: customPath.isEmpty
                        ? NSLocalizedString("选择...", comment: "Select")
                        : NSLocalizedString("更改…", comment: "Storage: choose another folder"),
                    showDivider: false
                ) {
                    selectFolder()
                }
            }
        }
    }

    /// What the last run did, in the row itself rather than in a separate window.
    private var maintenanceSubtitle: String {
        if isMaintenanceRunning {
            return NSLocalizedString("正在整理，请稍候…", comment: "Maintenance running")
        }
        guard let report = maintenanceReport else {
            return NSLocalizedString("移除过期和无效的记录", comment: "Maintenance summary")
        }
        let separator = " · "
        switch report.action {
        case .rollback:
            return NSLocalizedString("已撤回整理", comment: "Maintenance report: rolled back")
        case .maintenance:
            let freed = max(0, report.storageBytesBefore - report.storageBytesAfter)
            return [
                NSLocalizedString("整理完成", comment: "Maintenance report: done"),
                NSLocalizedString("删除记录", comment: "Maintenance report: deleted records") + " "
                    + String.localizedStringWithFormat(NSLocalizedString("%d 条", comment: "Item count"), report.deletedItemCount),
                NSLocalizedString("净释放空间", comment: "Maintenance report: net freed") + " "
                    + Self.formatBytes(freed)
            ].joined(separator: separator)
        }
    }

    var currentStoragePath: String {
        if useCustomStorage, !customPath.isEmpty {
            return customPath
        }
        return DeckDataStore.shared.getStoragePath()
    }
}
