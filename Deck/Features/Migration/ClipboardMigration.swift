// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Looks for the history of other clipboard apps and imports it. The welcome window and the settings
/// show the same one, so an import goes on when either is closed.
@MainActor
@Observable
final class ClipboardMigration {
    static let shared = ClipboardMigration()

    let sources = [
        MigrationSourceInfo(id: "maccy", adapter: MaccyMigrationAdapter(), icon: "tray.and.arrow.down.fill"),
        MigrationSourceInfo(id: "paste", adapter: PasteMigrationAdapter(), icon: "doc.on.clipboard"),
        MigrationSourceInfo(id: "pastenow", adapter: PasteNowMigrationAdapter(), icon: "clipboard"),
        MigrationSourceInfo(id: "flycut", adapter: FlycutMigrationAdapter(), icon: "scissors"),
        MigrationSourceInfo(id: "pastebar", adapter: PasteBarMigrationAdapter(), icon: "square.stack.3d.up.fill"),
        MigrationSourceInfo(id: "cliperx", adapter: CliperXMigrationAdapter(), icon: "arrow.down.document.fill")
    ]

    private var statuses: [String: MigrationStatus] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    private init() {}

    // MARK: - State

    func status(of source: MigrationSourceInfo) -> MigrationStatus {
        statuses[source.id] ?? .idle
    }

    /// The apps on this Mac that have a history.
    var detectedSources: [MigrationSourceInfo] {
        sources.filter { status(of: $0).isDetected }
    }

    /// The apps whose items wait to be imported.
    var importableSources: [MigrationSourceInfo] {
        sources.filter {
            if case .ready(let count) = status(of: $0) { return count > 0 }
            return false
        }
    }

    var isScanning: Bool {
        sources.contains { !status(of: $0).isScanSettled }
    }

    var isImporting: Bool {
        sources.contains {
            if case .importing = status(of: $0) { return true }
            return false
        }
    }

    // MARK: - Actions

    /// Looks at every app again, except for those that are being imported or were.
    func scan() {
        for source in sources {
            switch status(of: source) {
            case .scanning, .importing, .success:
                continue
            case .idle, .notFound, .ready, .failed:
                scan(source)
            }
        }
    }

    func scan(_ source: MigrationSourceInfo) {
        guard !status(of: source).isBusy else { return }
        statuses[source.id] = .scanning
        tasks[source.id] = Task {
            guard source.adapter.storageURL() != nil else {
                statuses[source.id] = .notFound
                return
            }
            do {
                statuses[source.id] = .ready(count: try await source.adapter.scanItemCount())
            } catch {
                statuses[source.id] = .failed(message: Self.message(for: error, appName: source.displayName))
            }
        }
    }

    func importItems(from source: MigrationSourceInfo) {
        guard !isImporting else { return }
        tasks[source.id] = Task { await runImport(from: source) }
    }

    /// Imports one app after the other.
    func importAll() {
        guard !isImporting else { return }
        let waiting = importableSources
        guard let first = waiting.first else { return }
        tasks[first.id] = Task {
            for source in waiting {
                await runImport(from: source)
            }
        }
    }

    private func runImport(from source: MigrationSourceInfo) async {
        var total = 0
        if case .ready(let count) = status(of: source) { total = count }
        statuses[source.id] = .importing(progress: ClipboardMigrationProgress(imported: 0, total: total))

        let report: (ClipboardMigrationProgress) -> Void = { progress in
            Task { @MainActor in
                // A report can arrive after the import has ended.
                guard case .importing = self.status(of: source) else { return }
                self.statuses[source.id] = .importing(progress: progress)
            }
        }
        let reason = String(
            format: NSLocalizedString("验证身份以导入 %@ 数据", comment: "Migration auth reason"),
            source.displayName
        )
        do {
            let count: Int
            switch source.adapter {
            case let maccy as MaccyMigrationAdapter:
                count = try await maccy.importItems(authenticationReason: reason, progress: report)
            case let cliperX as CliperXMigrationAdapter:
                count = try await cliperX.importItems(authenticationReason: reason, progress: report)
            default:
                count = try await source.adapter.importItems(progress: report)
            }
            statuses[source.id] = .success(count: count)
            if count > 0 {
                OCRBacklog.shared.start(readingAgain: false)
            }
        } catch {
            statuses[source.id] = .failed(message: Self.message(for: error, appName: source.displayName))
        }
    }

    private static func message(for error: Error, appName: String) -> String {
        guard let error = error as? MigrationError else { return error.localizedDescription }
        switch error {
        case .sourceNotFound:
            return String(format: NSLocalizedString("找不到 %@ 的数据。", comment: "Import: the data of an app is missing"), appName)
        case .authenticationFailed:
            return NSLocalizedString("身份验证失败", comment: "Import: authentication failed")
        case .schemaUnsupported:
            return String(format: NSLocalizedString("不支持此版本的 %@。", comment: "Import: the version of an app is not supported"), appName)
        case .openFailed(let detail):
            log.error("Import: can't open the data of \(appName): \(detail)")
            return String(format: NSLocalizedString("无法打开 %@ 的数据。", comment: "Import: the data of an app can't be opened"), appName)
        case .queryFailed(let detail):
            log.error("Import: can't read the data of \(appName): \(detail)")
            return String(format: NSLocalizedString("无法读取 %@ 的数据。", comment: "Import: the data of an app can't be read"), appName)
        }
    }
}

#if DEBUG
extension ClipboardMigration {
    /// Shows these states instead of what is on this Mac, for pictures of the windows.
    func show(_ states: [String: MigrationStatus]) {
        statuses = states
    }
}
#endif
