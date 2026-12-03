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

enum WelcomePageKind {
    case intro
    case quickAccess
    case queueMode
    case smartRules
    case contextAware
    case security
    case migration
    case start
}

struct WelcomePage: Identifiable {
    let id = UUID()
    let kind: WelcomePageKind
    let title: String
    let description: String
    let imageName: String
}

struct WelcomePageView: View {
    let page: WelcomePage

    private static let titleColor = Color(light: "000000", dark: "FFFFFF")
    private static let descColor = Color(light: "555555", dark: "AAAAAA")

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(page.title)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Self.titleColor)
                .padding(.bottom, 14)

            Text(page.description)
                .font(.system(size: 15))
                .foregroundStyle(Self.descColor)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 40)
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

private struct MigrationSourceInfo: Identifiable {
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

private struct WelcomeMigrationPageView: View {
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

final class WelcomeWindowController: NSWindowController {
    static let shared = WelcomeWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1026, height: 500),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        window.title = NSLocalizedString("欢迎使用 Deck", comment: "Welcome: window title")
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.center()
        window.isReleasedWhenClosed = false

        let welcomeView = WelcomeView {
            WelcomeWindowController.shared.closeWindow()
            // Open settings after welcome
            SettingsWindowController.shared.showWindow()
        }

        window.contentView = NSHostingView(rootView: welcomeView)

        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeWindow() {
        window?.close()
    }
}

#Preview {
    WelcomeView(onComplete: {})
}
