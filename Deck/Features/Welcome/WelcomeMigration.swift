// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The apps whose history can be imported, and how far each of them is.
struct WelcomeMigration: View {
    let migration: ClipboardMigration

    var body: some View {
        let sources = migration.detectedSources
        VStack(spacing: 10) {
            SettingsCard {
                ForEach(sources) { source in
                    row(source, isLast: source.id == sources.last?.id)
                }
            }
            SettingsFooterText(NSLocalizedString("Deck 只读取这些 App 的数据，不会更改。", comment: "Import from other apps: their data stays as it is"))
        }
        .multilineTextAlignment(.leading)
    }

    private func row(_ source: MigrationSourceInfo, isLast: Bool) -> some View {
        let status = migration.status(of: source)
        return VStack(spacing: 0) {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                MigrationSourceBrandIcon(
                    systemName: source.icon,
                    bundleImageName: MigrationSourceBrandImage.assetName(for: source.id),
                    brandFillScale: MigrationSourceBrandImage.brandFillScale(for: source.id),
                    containerSize: 28
                )
                SettingsRowText(title: source.displayName, subtitle: detail(of: status))
                Spacer(minLength: 0)
                switch status {
                case .scanning:
                    ProgressView().controlSize(.small)
                case .importing(let progress):
                    ProgressView(value: progress.total > 0 ? progress.fraction : nil)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                case .success:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(SettingsColors.success)
                case .idle, .notFound, .ready, .failed:
                    EmptyView()
                }
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .frame(minHeight: 50)
            if !isLast { SettingsDivider() }
        }
    }

    private func detail(of status: MigrationStatus) -> String? {
        switch status {
        case .ready(let count):
            return String.localizedStringWithFormat(NSLocalizedString("%d 条记录", comment: "Import from other apps: number of items"), count)
        case .importing(let progress) where progress.total > 0:
            return String.localizedStringWithFormat(NSLocalizedString("正在导入：%d / %d", comment: "Welcome: migration importing"), progress.imported, progress.total)
        case .importing:
            return NSLocalizedString("正在导入…", comment: "Welcome: migration importing unknown")
        case .success(let count):
            return String.localizedStringWithFormat(NSLocalizedString("已导入 %d 条记录", comment: "Import from other apps: done"), count)
        case .failed(let message):
            return message
        case .idle, .scanning, .notFound:
            return nil
        }
    }
}
