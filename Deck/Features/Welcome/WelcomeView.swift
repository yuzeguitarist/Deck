// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct WelcomeView: View {
    @State private var currentPage = 0
    @State private var migrationStatuses: [String: MigrationStatus] = [:]
    @State private var scannedSources: Set<String> = []
    @State private var migrationTasks: [String: Task<Void, Never>] = [:]
    @State private var bulkMigrationTask: Task<Void, Never>?
    @State private var migrationPageVisibilityResolved = false
    @State private var includeMigrationPage = true
    var onComplete: () -> Void

    private let migrationSources: [MigrationSourceInfo] = [
        MigrationSourceInfo(
            id: "maccy",
            adapter: MaccyMigrationAdapter(),
            icon: "tray.and.arrow.down.fill"
        ),
        MigrationSourceInfo(
            id: "paste",
            adapter: PasteMigrationAdapter(),
            icon: "doc.on.clipboard"
        ),
        MigrationSourceInfo(
            id: "pastenow",
            adapter: PasteNowMigrationAdapter(),
            icon: "clipboard"
        ),
        MigrationSourceInfo(
            id: "flycut",
            adapter: FlycutMigrationAdapter(),
            icon: "scissors"
        ),
        MigrationSourceInfo(
            id: "pastebar",
            adapter: PasteBarMigrationAdapter(),
            icon: "square.stack.3d.up.fill"
        ),
        MigrationSourceInfo(
            id: "cliperx",
            adapter: CliperXMigrationAdapter(),
            icon: "arrow.down.document.fill"
        )
    ]
    private let pages: [WelcomePage] = [
        WelcomePage(
            kind: .intro,
            title: NSLocalizedString("欢迎使用 Deck", comment: "Welcome: title page 1"),
            description: NSLocalizedString("Deck 是一款智能剪贴板管理工具，帮助你高效管理和使用复制的内容。", comment: "Welcome: description page 1"),
            imageName: "welcome_01"
        ),
        WelcomePage(
            kind: .quickAccess,
            title: NSLocalizedString("快速访问", comment: "Welcome: title page 2"),
            description: String(
                format: NSLocalizedString("使用快捷键 %@ 随时呼出 Deck 面板，方向键导航，回车键粘贴。", comment: "Welcome: description page 2"),
                (HotKeyManager.shared.getHotKey(key: "app_launch")?.shortcut ?? .defaultAppLaunch).displayString
            ),
            imageName: "welcome_02"
        ),
        WelcomePage(
            kind: .queueMode,
            title: NSLocalizedString("队列模式", comment: "Welcome: title page queue mode"),
            description: String(
                format: NSLocalizedString("使用 ⌥Q 开启队列模式，⌘+数字选择多条记录，%@ 依次粘贴。", comment: "Welcome: description page queue mode"),
                DeckUserDefaults.queuePasteShortcut.displayString
            ),
            imageName: "welcome_03"
        ),
        WelcomePage(
            kind: .smartRules,
            title: NSLocalizedString("智能规则", comment: "Welcome: title page 3"),
            description: NSLocalizedString("创建自动化工作流：自动添加标签、转换文本、复制到指定应用。", comment: "Welcome: description page 3"),
            imageName: "welcome_04"
        ),
        WelcomePage(
            kind: .contextAware,
            title: NSLocalizedString("上下文感知", comment: "Welcome: title page 4"),
            description: NSLocalizedString("根据当前使用的应用智能排序，在 Xcode 中优先显示代码，在设计软件中优先显示颜色。", comment: "Welcome: description page 4"),
            imageName: "welcome_05"
        ),
        WelcomePage(
            kind: .security,
            title: NSLocalizedString("安全保护", comment: "Welcome: title page 5"),
            description: NSLocalizedString("支持 Touch ID 生物识别保护，剪贴板数据加密存储，保障隐私安全。", comment: "Welcome: description page 5"),
            imageName: "welcome_06"
        ),
        WelcomePage(
            kind: .migration,
            title: NSLocalizedString("迁移剪贴板记录", comment: "Welcome: title page migration"),
            description: NSLocalizedString("自动检测已安装的剪贴板应用，并一键迁移历史记录。", comment: "Welcome: description page migration"),
            imageName: "welcome_07"
        ),
        WelcomePage(
            kind: .start,
            title: NSLocalizedString("开始使用", comment: "Welcome: title page 6"),
            description: NSLocalizedString("Deck 已准备就绪！点击下方按钮开始使用，祝你使用愉快！", comment: "Welcome: description page 6"),
            imageName: "welcome_08"
        )
    ]

    @State private var isHoveringClose = false

    private static let welcomeForeground = Color(light: "000000", dark: "FFFFFF")
    private static let welcomeBackground = Color(light: "FFFFFF", dark: "1A1A1A")

    var body: some View {
        let activePages = displayedPages
        let lastPageIndex = max(activePages.count - 1, 0)
        let safePageIndex = min(max(currentPage, 0), lastPageIndex)
        let page = activePages[safePageIndex]

        HStack(spacing: 0) {
            // MARK: - Left panel: text content
            ZStack(alignment: .leading) {
                Group {
                    if page.kind == .migration {
                        WelcomeMigrationPageView(
                            page: page,
                            sources: migrationSources,
                            statusProvider: { source in status(for: source) },
                            onImport: { source in startImport(for: source) },
                            onRescan: { source in scanMigration(source: source, force: true) },
                            onImportAll: startBulkImport,
                            isBusy: isMigrationBusy
                        )
                    } else {
                        WelcomePageView(page: page)
                    }
                }
                .id(safePageIndex)
                .transition(.opacity)
                .padding(.leading, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .layoutPriority(1)

            // MARK: - Right panel: image + overlay controls
            ZStack {
                // Background image — fill height, anchor bottom-trailing, clip overflow
                Image(page.imageName)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 418, height: 500)
                    .frame(width: 418, height: 500, alignment: .bottomTrailing)
                    .clipped()
                    .id(page.imageName)
                    .transition(.opacity)

                welcomeSymbolOverlay(for: safePageIndex)
                    .id(safePageIndex)
                    .transition(.opacity)

                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        Button {
                            onComplete()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Self.welcomeForeground)
                                .frame(width: 28, height: 28)
                                .background(
                                    Circle()
                                        .fill(.ultraThinMaterial)
                                        .shadow(color: .black.opacity(isHoveringClose ? 0.3 : 0), radius: 6, y: 2)
                                )
                                .clipShape(Circle())
                                .opacity(isHoveringClose ? 1.0 : 0.7)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .onHover { hovering in
                            withAnimation(.easeInOut(duration: 0.15)) {
                                isHoveringClose = hovering
                            }
                        }
                        .padding(.top, 12)
                        .padding(.trailing, 12)
                    }

                    Spacer()

                    HStack {
                        if safePageIndex > 0 {
                            Button {
                                withAnimation(.easeInOut(duration: 0.3)) {
                                    currentPage = max(safePageIndex - 1, 0)
                                }
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Self.welcomeForeground)
                                    .frame(width: 34, height: 34)
                                    .background(.ultraThinMaterial)
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                        }

                        Spacer()

                        Button {
                            if safePageIndex < lastPageIndex {
                                withAnimation(.easeInOut(duration: 0.3)) {
                                    currentPage = min(safePageIndex + 1, lastPageIndex)
                                }
                            } else {
                                onComplete()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(welcomeActionTitle(for: safePageIndex, totalPages: activePages.count))
                                    .font(.system(size: 13, weight: .semibold))
                                if safePageIndex == lastPageIndex {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                }
                            }
                            .foregroundStyle(Self.welcomeForeground)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(.ultraThinMaterial)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
            .frame(width: 418, height: 500)
            .clipped()
        }
        .frame(width: 1026, height: 500)
        .background(Self.welcomeBackground)
        .clipShape(RoundedRectangle(cornerRadius: 30))
        .onAppear {
            scanMigrationSources()
        }
        .onChange(of: currentPage) { _, newValue in
            let safeIndex = min(max(newValue, 0), max(activePages.count - 1, 0))
            if safeIndex != newValue {
                currentPage = safeIndex
                return
            }
            if !activePages.isEmpty, activePages[safeIndex].kind == .migration {
                scanMigrationSources()
            }
        }
    }

    private var displayedPages: [WelcomePage] {
        if migrationPageVisibilityResolved, !includeMigrationPage {
            return pages.filter { $0.kind != .migration }
        }
        return pages
    }

    private func welcomeActionTitle(for index: Int, totalPages: Int) -> String {
        let lastPageIndex = max(totalPages - 1, 0)
        if index == 0 {
            return NSLocalizedString("Get Started!", comment: "Welcome: first page action")
        } else if index < lastPageIndex {
            return NSLocalizedString("Next", comment: "Welcome: next page action")
        } else {
            return NSLocalizedString("Let's go!", comment: "Welcome: last page action")
        }
    }

    @ViewBuilder
    private func welcomeSymbolOverlay(for pageIndex: Int) -> some View {
        let page = displayedPages[pageIndex]
        let symbolName: String? = {
            switch page.kind {
            case .intro: return "hand.palm.facing"
            case .quickAccess: return "bolt"
            case .queueMode: return "list.number"
            case .smartRules: return "wand.and.sparkles"
            case .contextAware: return "sparkles.rectangle.stack"
            case .security: return "touchid"
            case .migration: return "tray.and.arrow.down"
            case .start: return nil
            }
        }()

        if let symbolName {
            if #available(macOS 15.0, *) {
                welcomeAnimatedSymbol(name: symbolName, kind: page.kind)
            } else {
                Image(systemName: symbolName)
                    .font(.system(size: 64, weight: .medium))
                    .foregroundStyle(.black)
                    .symbolRenderingMode(.monochrome)
            }
        }
    }

    @available(macOS 15.0, *)
    @ViewBuilder
    private func welcomeAnimatedSymbol(name: String, kind: WelcomePageKind) -> some View {
        switch kind {
        case .intro:
            Image(systemName: name)
                .font(.system(size: 64, weight: .medium))
                .foregroundStyle(.black)
                .symbolRenderingMode(.monochrome)
                .symbolEffect(.wiggle, options: .nonRepeating)
        case .security:
            Image(systemName: name)
                .font(.system(size: 64, weight: .medium))
                .foregroundStyle(.black)
                .symbolRenderingMode(.monochrome)
                .symbolEffect(.bounce, options: .nonRepeating)
        default:
            Image(systemName: name)
                .font(.system(size: 64, weight: .medium))
                .foregroundStyle(.black)
                .symbolRenderingMode(.monochrome)
                .symbolEffect(.bounce, options: .nonRepeating)
        }
    }

    private var isMigrationBusy: Bool {
        migrationStatuses.values.contains { $0.isBusy }
    }

    private func status(for source: MigrationSourceInfo) -> MigrationStatus {
        migrationStatuses[source.id] ?? .idle
    }

    private func setStatus(_ status: MigrationStatus, for source: MigrationSourceInfo) {
        migrationStatuses[source.id] = status
        resolveMigrationPageVisibilityIfNeeded()
    }

    private func resolveMigrationPageVisibilityIfNeeded() {
        guard !migrationPageVisibilityResolved else { return }

        let statuses = migrationSources.map { status(for: $0) }
        let allScanFinished = statuses.allSatisfy { $0.isScanSettled }
        guard allScanFinished else { return }

        includeMigrationPage = statuses.contains { $0.hasImportableContent }
        migrationPageVisibilityResolved = true

        guard !includeMigrationPage else { return }
        let hiddenMigrationPages = pages.filter { $0.kind != .migration }
        let maxIndex = max(hiddenMigrationPages.count - 1, 0)
        if currentPage > maxIndex {
            currentPage = maxIndex
        }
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

        let readySources = migrationSources.filter {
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
