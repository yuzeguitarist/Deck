// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The other clipboard apps on this Mac, and importing their history.
struct ClipboardMigrationPage: View {
    private let migration = ClipboardMigration.shared
    /// Apps found since the page opened. They keep their row while Deck looks again.
    @State private var found: Set<String> = []
    /// Looking again can take an instant; this keeps the indicator visible long enough to be seen.
    @State private var isLookingAgain = false

    var body: some View {
        SettingsPage {
            SettingsSubpageHeader(title: NSLocalizedString("从其他 App 导入", comment: "Import the history of other clipboard apps")) {
                let canImportAll = migration.importableSources.count > 1
                Button(NSLocalizedString("全部导入", comment: "Import: import the history of all apps found")) {
                    migration.importAll()
                }
                .buttonStyle(SettingsButtonStyle(role: .primary))
                .disabled(!canImportAll || migration.isImporting)
                // Stays in the layout, so the page does not move when the last app is under way.
                .opacity(canImportAll ? 1 : 0)
                .accessibilityHidden(!canImportAll)
            }

            SettingsSection(
                NSLocalizedString("此 Mac 上的 App", comment: "Import: section with the clipboard apps found"),
                footer: NSLocalizedString("Deck 仅读取其他 App 的数据，不会更改。导入的记录按原来的时间排列。", comment: "Import: other apps' data stays as it is; imported items keep their time")
            ) {
                let sources = visibleSources
                if !sources.isEmpty {
                    ForEach(sources) { source in
                        ClipboardMigrationRow(source: source, showDivider: source.id != sources.last?.id)
                    }
                } else if migration.isScanning && !isLookingAgain {
                    SettingsStatusLabel(state: .working, text: NSLocalizedString("正在查找…", comment: "Import: looking for other clipboard apps"))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                } else {
                    emptyState
                }
            } accessory: {
                if !visibleSources.isEmpty {
                    lookAgainButton
                }
            }
        }
        .onAppear {
            found = Set(migration.detectedSources.map(\.id))
            // An app waiting for its turn must not be looked at while the others are imported.
            if !migration.isImporting { migration.scan() }
        }
        .onChange(of: migration.detectedSources.map(\.id)) { _, ids in
            found.formUnion(ids)
        }
    }

    private var visibleSources: [MigrationSourceInfo] {
        migration.sources.filter {
            let status = migration.status(of: $0)
            return status.isDetected || (status == .scanning && found.contains($0.id))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            SettingsEmptyRow(
                title: NSLocalizedString("找不到可导入的 App", comment: "Import: no clipboard app with a history on this Mac"),
                subtitle: String(format: NSLocalizedString("支持 %@", comment: "Import: the clipboard apps Deck can import from"), migration.sourceNames)
            )
            Button(NSLocalizedString("重新查找", comment: "Import: look for clipboard apps again")) {
                lookAgain()
            }
            .buttonStyle(SettingsButtonStyle())
            .opacity(isLookingAgain ? 0 : 1)
            .overlay {
                if isLookingAgain {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var lookAgainButton: some View {
        if isLookingAgain {
            ProgressView()
                .controlSize(.small)
                .frame(width: 24, height: 24)
        } else {
            SettingsIconButton(systemName: "arrow.clockwise", help: NSLocalizedString("重新查找", comment: "Import: look for clipboard apps again")) {
                lookAgain()
            }
            .disabled(migration.isImporting)
        }
    }

    private func lookAgain() {
        guard !isLookingAgain else { return }
        isLookingAgain = true
        migration.scan()
        Task {
            repeat {
                try? await Task.sleep(for: .milliseconds(500))
            } while migration.isScanning
            isLookingAgain = false
        }
    }
}

/// An app, how many items it has, and the button that imports them or how far the import is.
private struct ClipboardMigrationRow: View {
    let source: MigrationSourceInfo
    let showDivider: Bool
    private let migration = ClipboardMigration.shared

    var body: some View {
        let status = migration.status(of: source)
        SettingsItemRow(
            icon: SettingsItemIcon(source: .image(ClipboardMigrationIcons.image(for: source))),
            title: source.displayName,
            subtitle: subtitle(for: status),
            showDivider: showDivider
        ) {
            switch status {
            case .idle, .notFound, .ready(0):
                EmptyView()
            case .scanning:
                ProgressView()
                    .controlSize(.small)
            case .ready:
                Button(NSLocalizedString("导入", comment: "Import")) {
                    migration.importItems(from: source)
                }
                .buttonStyle(SettingsButtonStyle())
                .disabled(migration.isImporting)
            case .importing(let progress):
                HStack(spacing: 8) {
                    SettingsFractionBar(fraction: progress.fraction, width: 120)
                    Text(min(progress.fraction, 1).formatted(.percent.precision(.fractionLength(0))))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(SettingsColors.textSecondary)
                        .frame(width: 36, alignment: .trailing)
                }
            case .success:
                SettingsStatusLabel(state: .on, text: NSLocalizedString("已导入", comment: "Import: the history of an app was imported"))
            case .failed:
                Button(NSLocalizedString("重试", comment: "Import: look at an app again after an error")) {
                    migration.scan(source)
                }
                .buttonStyle(SettingsButtonStyle())
                .disabled(migration.isImporting)
            }
        }
    }

    private func subtitle(for status: MigrationStatus) -> String? {
        switch status {
        case .idle, .notFound:
            return nil
        case .scanning:
            return NSLocalizedString("正在查找…", comment: "Import: looking for other clipboard apps")
        case .ready(0):
            return NSLocalizedString("没有可导入的记录", comment: "Import: an app has no items")
        case .ready(let count), .success(let count):
            return itemCount(count)
        case .importing(let progress):
            return itemCount(progress.total)
        case .failed(let message):
            return message
        }
    }

    private func itemCount(_ count: Int) -> String {
        String.localizedStringWithFormat(NSLocalizedString("%d 条", comment: "Item count"), count)
    }
}

extension ClipboardMigration {
    /// The apps Deck can import from, for a line of text.
    var sourceNames: String {
        sources.map(\.displayName).joined(separator: NSLocalizedString("、", comment: "List separator"))
    }
}

/// The apps' own icons, drawn once: the rows change with every step of an import.
@MainActor
private enum ClipboardMigrationIcons {
    private static var cache: [String: NSImage] = [:]

    static func image(for source: MigrationSourceInfo) -> NSImage {
        if let cached = cache[source.id] { return cached }
        let renderer = ImageRenderer(content: MigrationSourceBrandIcon(
            systemName: source.icon,
            bundleImageName: MigrationSourceBrandImage.assetName(for: source.id),
            brandFillScale: MigrationSourceBrandImage.brandFillScale(for: source.id),
            containerSize: SettingsMetrics.itemIconSize
        ))
        renderer.scale = 3
        let image = renderer.nsImage ?? NSImage()
        cache[source.id] = image
        return image
    }
}
