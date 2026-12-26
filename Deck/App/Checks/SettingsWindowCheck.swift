// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Settings check for isolated debug runs (DECK_MEMOPT_SCENARIO=settings).
// Opens the real settings window, visits every page and opens every menu on it, and fails
// when a menu leaves the area it has to stay in or the statistics are wrong. With
// DECK_MEMOPT_OUTPUT set to a folder it also writes pictures of each page, light and dark, and of
// each open menu there. DECK_MEMOPT_RUN picks pages by name, separated by commas. Pages write
// files under the home folder, so the run needs CFFIXED_USER_HOME set to a folder of its own; the
// preferences they save are put back when the run ends. The window stays behind the desktop.
// DECK_MEMOPT_RUN=try opens it in front with a sample history, to be used by hand.

import AppKit
import DeckSync

@MainActor
enum SettingsWindowCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func run(output: String) async throws {
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], !home.isEmpty else {
            throw Failure(description: "set CFFIXED_USER_HOME to an empty folder; settings pages write files under the home folder")
        }
        // CFFIXED_USER_HOME does not move preferences, so they are restored instead.
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer { restorePreferences(savedPreferences, domain: domain) }

        NSApp.setActivationPolicy(.accessory)
        try checkAppearanceAwareAppIcons()
        guard let window = SettingsWindowController.shared.window else { throw Failure(description: "settings window missing") }
        if MemOptIsolation.active?.run == "try" {
            try await fillHistory()
            SettingsWindowController.shared.showWindow()
            repeat {
                try await Task.sleep(for: .seconds(1))
            } while window.isVisible || window.isMiniaturized
            return
        }
        showBehindDesktop(window)
        let folder = output.isEmpty ? nil : URL(fileURLWithPath: output, isDirectory: true)
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        try await settle(milliseconds: 1200)
        let navigation = SettingsNavigationState.shared
        var pages: [(String, () async throws -> Void)] = SettingsTab.allCases.map { tab in
            (tab.rawValue, { navigation.open(tab) })
        }
        pages.append(("smart-rule-editor", {
            navigation.open(.smartRules)
            navigation.push(.smartRule(nil))
        }))
        pages.append(("plugin-guide", {
            navigation.open(.scriptPlugins)
            navigation.push(.pluginGuide)
        }))
        let templates = TemplateLibraryService.shared
        let library = templates.libraries.first ?? templates.createLibrary(name: "Replies")
        if templates.getItemCount(for: library) == 0 {
            templates.addTextItem("Thanks, I will get back to you soon.", to: library)
            templates.addTextItem("https://example.com/docs", to: library)
        }
        pages.append(("template-library", {
            navigation.open(.templateLibrary)
            navigation.push(.templateLibrary(library.id))
        }))
        pages += migrationPages(navigation) + statisticsPages(navigation) + cloudSyncPages(navigation)

        let picked = Set((MemOptIsolation.active?.run ?? "").split(separator: ",").map(String.init)).intersection(pages.map(\.0))
        var visited = 0
        var menuCount = 0
        for (index, page) in pages.enumerated() where picked.isEmpty || picked.contains(page.0) {
            try await page.1()
            try await settle(milliseconds: 900)
            let name = String(format: "%02d-%@", index, page.0)
            try checkFits(window, page: name)
            if let folder {
                for (appearance, suffix) in [(NSAppearance.Name.aqua, ""), (.darkAqua, "-dark")] {
                    window.appearance = NSAppearance(named: appearance)
                    try await settle(milliseconds: 150)
                    try captureScrolling(window, into: folder, name: name + suffix)
                }
                window.appearance = nil
            }
            menuCount += try await checkMenus(on: window, page: name, folder: folder)
            visited += 1
        }
        if picked.isEmpty || picked.contains(SettingsTab.general.rawValue) { try await checkInputMonitoringRow(window, folder: folder) }
        print("SETTINGS_PAGES \(visited) MENUS \(menuCount)")
        window.close()
        if let folder, picked.isEmpty {
            try await captureUpdateWindow(to: folder.appendingPathComponent(String(format: "%02d-update.png", pages.count)))
        }
    }

    /// Shows the window below the desktop picture, where nobody is disturbed and nothing disturbs it,
    /// and lets it draw as the key window of the active app.
    static func showBehindDesktop(_ window: NSWindow) {
        let always: @convention(block) (AnyObject) -> Bool = { _ in true }
        for name in ["isKeyWindow", "isMainWindow", "hasKeyAppearance", "hasMainAppearance", "_hasActiveAppearance"] {
            class_addMethod(SettingsWindow.self, NSSelectorFromString(name), imp_implementationWithBlock(always), "B@:")
        }
        window.animationBehavior = .none
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.orderFrontRegardless()
    }

    // MARK: - Pages with sample data

    /// The import page as it is on this empty home folder, and with other clipboard apps.
    private static func migrationPages(_ navigation: SettingsNavigationState) -> [(String, () async throws -> Void)] {
        func page(_ name: String, _ states: [String: MigrationStatus]) -> (String, () async throws -> Void) {
            (name, {
                ClipboardMigration.shared.show([:])
                navigation.open(.general)
                try await settle(milliseconds: 100)
                navigation.open(.storage)
                navigation.push(.clipboardMigration)
                // The page looks for apps when it opens.
                try await settle(milliseconds: 300)
                guard ClipboardMigration.shared.detectedSources.isEmpty else {
                    throw Failure(description: "\(name): found an app in an empty home folder")
                }
                ClipboardMigration.shared.show(states)
            })
        }
        func importing(_ imported: Int, of total: Int) -> MigrationStatus {
            .importing(progress: ClipboardMigrationProgress(imported: imported, total: total))
        }
        let nothing = Dictionary(uniqueKeysWithValues: ClipboardMigration.shared.sources.map { ($0.id, MigrationStatus.notFound) })
        return [
            page("migration-empty", nothing),
            page("migration", nothing.merging(["maccy": .ready(count: 1_204), "paste": .ready(count: 9_860), "pastebar": .ready(count: 0)]) { $1 }),
            page("migration-importing", nothing.merging([
                "maccy": .success(count: 1_198), "paste": importing(4_230, of: 9_860), "pastenow": .ready(count: 86),
                "flycut": .failed(message: String(format: NSLocalizedString("不支持此版本的 %@。", comment: "Import: the version of an app is not supported"), "Flycut")),
                "cliperx": .ready(count: 312)
            ]) { $1 })
        ]
    }

    /// Sync in every state.
    private static func cloudSyncPages(_ navigation: SettingsNavigationState) -> [(String, () async throws -> Void)] {
        let now = Date()
        let devices = [
            DeviceProfile(id: "1", name: "MacBook Pro", model: .mac, seen: now),
            DeviceProfile(id: "2", name: "iPhone", model: .phone, seen: now.addingTimeInterval(-3_600)),
            DeviceProfile(id: "3", name: "iPad", model: .tablet, seen: now.addingTimeInterval(-40 * 86_400))
        ]
        let problems: [CloudStatus.Problem] = [
            .noAccount, .restricted, .waitingForKey, .needsPairing, .claimChanged, .storageFull, .waitingForRoom, .offline, .unavailable, .accountChanged, .dataDeleted
        ]
        let states: [(String, CloudStatus, [DeviceProfile], Int)] = [
            ("starting", .starting, [], 0), ("sending", .sending(12), devices, 0),
            ("originals", .sending(0, bytes: 480_000_000), devices, 616),
            ("mixed", .sending(12, bytes: 42_000_000, waiting: 438_000_000), devices, 47),
            ("changes", .sending(12, waiting: 438_000_000), devices, 2),
            ("waiting", .sending(0, waiting: 438_000_000), devices, 2),
            ("resealing", .resealing(120), devices, 0), ("up-to-date", .upToDate(now), devices, 0)
        ] + problems.map { ($0.rawValue, .problem($0), devices, 0) }
        return states.map { name, status, devices, originals in
            ("cloudSync-\(name)", {
                navigation.open(.general)
                try await settle(milliseconds: 100)
                let service = CloudSyncService.shared
                service.show(status, devices: devices, nearby: ["2": .network], remainingOriginals: originals)
                if case .sending(let documents, let bytes, let waiting) = status {
                    let active = name != "waiting"
                    let total = Int64(bytes + waiting).formatted(.byteCount(style: .file))
                    guard service.isBusy == active, (service.status.labelState == .working) == active,
                          let details = service.status.uploadDetails(originals: service.remainingOriginals),
                          documents == 0 || details.contains(documents.formatted()),
                          originals == 0 || (details.contains(originals.formatted()) && details.contains(total)),
                          waiting == 0 || details.contains(Int64(waiting).formatted(.byteCount(style: .file))) else {
                        throw Failure(description: "\(name): incorrect sync activity or remaining uploads")
                    }
                }
                navigation.open(.cloudSync)
            })
        } + [
            ("cloudSync-nearby", {
                CloudSyncService.shared.show(.off, devices: devices, nearby: ["2": .bluetooth], isCloudOn: false, mode: nil)
                navigation.open(.cloudSync)
            }),
            ("cloudSync-no-bluetooth", {
                CloudSyncService.shared.show(.off, devices: devices, isCloudOn: false, mode: nil, bluetooth: .notAllowed)
                navigation.open(.cloudSync)
            }),
            ("cloudSync-off", {
                CloudSyncService.shared.show(.off, devices: [], isCloudOn: false, isNearbyOn: false, mode: nil)
                navigation.open(.cloudSync)
            })
        ] + keyGuestPages(navigation, devices + [DeviceProfile(id: "4", name: "Mac mini", model: .mac, seen: now)])
    }

    /// The choice of who gets the new key: this Mac has met only the iPhone, it has met nobody, nearby sync is off,
    /// and the Mac has not answered yet.
    private static func keyGuestPages(_ navigation: SettingsNavigationState, _ devices: [DeviceProfile]) -> [(String, () async throws -> Void)] {
        let states: [(String, isNearbyOn: Bool, nearby: [String: NearbyWay], guests: Set<String>, isAsking: Bool)] = [
            ("cloudSync-key-guests", true, ["2": .network], ["2"], false),
            ("cloudSync-key-guests-none-met", true, [:], [], false),
            ("cloudSync-key-guests-no-nearby", false, [:], [], false),
            ("cloudSync-key-guests-asking", true, ["2": .network], ["2"], true)
        ]
        return states.map { name, isNearbyOn, nearby, guests, isAsking in
            (name, {
                navigation.open(.general)
                try await settle(milliseconds: 100)
                CloudSyncService.shared.show(
                    .upToDate(Date()), devices: devices, nearby: nearby, isNearbyOn: isNearbyOn, keyGuests: guests, isAskingForKeyGuests: isAsking)
                navigation.open(.cloudSync)
            })
        }
    }

    /// The statistics without a history, with one, and while the history is protected.
    private static func statisticsPages(_ navigation: SettingsNavigationState) -> [(String, () async throws -> Void)] {
        func open() async throws {
            // Leaving first makes it a new page.
            navigation.open(.general)
            try await settle(milliseconds: 100)
            navigation.open(.storage)
            navigation.push(.statistics)
        }
        return [
            ("statistics-empty", {
                // Fails when a page visited before has stored clips.
                guard await DeckSQLManager.shared.count() == 0 else { throw Failure(description: "the isolated history is not empty") }
                try await open()
            }),
            ("statistics", {
                try await fillHistory()
                try await open()
            }),
            ("statistics-locked", {
                MemOptIsolation.isProtected = true
                try await open()
                try await settle(milliseconds: 300)
                MemOptIsolation.isProtected = false
            })
        ]
    }

    /// Stores clips from several apps and days, and checks that the statistics count them.
    private static func fillHistory() async throws {
        let manager = DeckSQLManager.shared
        guard await manager.count() == 0 else { return }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        /// Clips on each of the last days, today first, and before those.
        let days = [34, 61, 18, 9, 47, 72, 55, 180]
        let types: [(ClipItemType, Int)] = [(.text, 41), (.code, 22), (.url, 17), (.image, 11), (.file, 6), (.richText, 2), (.color, 1)]
        let apps: [(String, Int)] = [
            ("/System/Library/CoreServices/Finder.app", 11), ("/System/Applications/Notes.app", 38), ("/System/Applications/Mail.app", 20),
            ("/System/Applications/Utilities/Terminal.app", 14), ("/Applications/No Longer Installed.app", 9), ("/System/Applications/TextEdit.app", 5), ("", 3)
        ]
        func pick<Value>(_ shares: [(Value, Int)], _ position: Int) -> Value {
            var rest = position % shares.reduce(0) { $0 + $1.1 }
            return shares.first { rest -= $0.1; return rest < 0 }!.0
        }
        var items: [ClipboardItem] = []
        for (age, count) in days.enumerated() {
            guard let day = calendar.date(byAdding: .day, value: -age, to: today) else { continue }
            for _ in 0..<count {
                let position = items.count
                let text = "Sample clip \(position)"
                let path = pick(apps, position * 37)
                items.append(ClipboardItem(
                    pasteboardType: .string, data: Data(text.utf8), previewData: nil, timestamp: Int64(day.timeIntervalSince1970),
                    appPath: path, appName: ((path as NSString).lastPathComponent as NSString).deletingPathExtension,
                    searchText: text, contentLength: text.utf8.count, itemType: pick(types, position * 61)
                ))
            }
        }
        guard await manager.insertBatch(items).count == items.count else { throw Failure(description: "sample clips were not stored") }

        let start = Int64(today.timeIntervalSince1970)
        let counts = await manager.usageCounts(in: [start..<Int64.max, 0..<start])
        let mostUsed = await manager.mostUsedApps(limit: apps.count)
        func expected<Key: Hashable>(_ key: (ClipboardItem) -> Key) -> [Key: Int] {
            items.reduce(into: [:]) { $0[key($1), default: 0] += 1 }
        }
        guard counts.total == items.count, counts.ranges == [days[0], items.count - days[0]],
              Dictionary(uniqueKeysWithValues: counts.types.map { ($0.name, $0.count) }) == expected(\.itemType.rawValue),
              Dictionary(uniqueKeysWithValues: mostUsed.map { ($0.path, $0.count) }) == expected(\.appPath).filter({ !$0.key.isEmpty }) else {
            throw Failure(description: "statistics are wrong: \(counts) \(mostUsed)")
        }
    }

    /// Puts the app's preferences back as they were before the run.
    private static func restorePreferences(_ saved: [String: Any]?, domain: String) {
        if let saved {
            UserDefaults.standard.setPersistentDomain(saved, forName: domain)
        } else {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        CFPreferencesAppSynchronize(domain as CFString)
    }

    /// The window that offers a new version, filled with a sample release.
    private static func captureUpdateWindow(to url: URL) async throws {
        let sample = UpdateInfo(
            version: SemVer(9, 9, 9),
            tag: "v9.9.9",
            releasePageURL: URL(string: "https://example.com")!,
            downloadURL: URL(string: "https://example.com")!,
            releaseNotes: "## Improvements\n\n- First change\n- Second change\n\n## Fixes\n\n- A fix",
            publishedAt: nil,
            assetName: "Deck.dmg",
            assetSHA256: String(repeating: "0", count: 64),
            assetSize: nil,
            assetVersionTag: "9.9.9"
        )
        let controller = UpdatePromptWindowController.shared
        controller.window?.animationBehavior = .none
        controller.show(update: sample)
        try await settle(milliseconds: 600)
        if let window = controller.window {
            try capture(window, to: url)
        }
        controller.closeWindow()
    }

    /// Scrolls through the page and opens every menu button as it comes into view,
    /// checking where each menu went.
    private static func checkMenus(on window: NSWindow, page: String, folder: URL?) async throws -> Int {
        guard let host = SettingsMenuHostState.debugCurrent else { return 0 }
        var checked = Set<UUID>()
        for fraction in stride(from: 0.0, through: 1.0, by: 0.2) {
            scrollDetail(of: window, toFraction: fraction)
            try await settle(milliseconds: 250)
            let visible = CGRect(origin: .zero, size: host.debugSize)
            let triggers = host.debugTriggers
                .filter { !checked.contains($0.key) && visible.contains($0.value.frame) }
                .sorted { ($0.value.frame.minY, $0.value.frame.minX) < ($1.value.frame.minY, $1.value.frame.minX) }
            for (owner, trigger) in triggers {
                checked.insert(owner)
                trigger.open()
                try await settle(milliseconds: 120)
                guard host.presentation != nil else { continue }
                guard let frame = host.placedFrame, let bounds = host.placementBounds else {
                    throw Failure(description: "\(page): menu \(checked.count) was not placed")
                }
                let tolerance: CGFloat = 0.5
                guard frame.width > 0, frame.height > 0,
                      frame.minX >= bounds.minX - tolerance, frame.maxX <= bounds.maxX + tolerance,
                      frame.minY >= bounds.minY - tolerance, frame.maxY <= bounds.maxY + tolerance,
                      visible.contains(bounds) else {
                    throw Failure(description: "\(page): menu \(checked.count) at \(frame) leaves \(bounds)")
                }
                if let folder {
                    try capture(window, to: folder.appendingPathComponent("\(page)-menu-\(checked.count).png"))
                    // A list that scrolls is pictured again partway down, its rows passing under the search field.
                    if let list = menuScrollView(in: window, width: frame.width), let document = list.documentView,
                       document.frame.height > list.contentView.bounds.height + 1 {
                        setScroll(list, document: document, y: 60)
                        try await settle(milliseconds: 200)
                        try capture(window, to: folder.appendingPathComponent("\(page)-menu-\(checked.count)-scrolled.png"))
                    }
                }
                host.dismiss()
                try await settle(milliseconds: 60)
            }
        }
        scrollDetail(of: window, toFraction: 0)
        return checked.count
    }

    /// The row about Input Monitoring is there while macOS refuses the keys, and goes by itself once it allows them.
    private static func checkInputMonitoringRow(_ window: NSWindow, folder: URL?) async throws {
        func height() -> CGFloat { detailScrollView(in: window)?.documentView?.frame.height ?? 0 }
        func open() async throws {
            SettingsNavigationState.shared.open(.about)
            try await settle(milliseconds: 500)
            SettingsNavigationState.shared.open(.general)
            try await settle(milliseconds: 900)
        }
        try await open()
        let without = height()
        for allow in [{ InputMonitoringPermission.showRefused(with: .granted) }, { InputMonitoringPermission.tapWorks() }] {
            InputMonitoringPermission.showRefused(with: .denied)
            try await open()
            let with = height()
            guard with > without + 20 else { throw Failure(description: "no row about Input Monitoring: \(without) and \(with)") }
            allow()
            // The page looks again every five seconds.
            guard await MemOptBenchmark.wait(9, { abs(height() - without) < 1 }) else {
                throw Failure(description: "the row about Input Monitoring stays after it was allowed")
            }
        }
        if let folder { try capture(window, to: folder.appendingPathComponent("general-allowed.png")) }
    }

    /// A page wider than its column spills under the sidebar and out of the window.
    private static func checkFits(_ window: NSWindow, page: String) throws {
        guard let scrollView = detailScrollView(in: window), let root = window.contentView else {
            throw Failure(description: "\(page): page scroll view not found")
        }
        let frame = scrollView.convert(scrollView.bounds, to: nil)
        guard frame.minX >= SettingsMetrics.sidebarWidth - 1, frame.maxX <= root.bounds.maxX + 0.5 else {
            throw Failure(description: "\(page): page at \(frame) does not fit its column")
        }
    }

    private static func settle(milliseconds: Int) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    // MARK: - Pictures

    private static func captureScrolling(_ window: NSWindow, into folder: URL, name: String) throws {
        guard let scrollView = detailScrollView(in: window), let document = scrollView.documentView else {
            try capture(window, to: folder.appendingPathComponent("\(name).png"))
            return
        }
        let visible = scrollView.contentView.bounds.height
        let top = -scrollView.contentInsets.top
        let bottom = max(top, document.frame.height - visible)
        print("SETTINGS_SCROLL \(name) document \(document.frame.height) visible \(visible) inset \(scrollView.contentInsets.top)")
        var y = top
        var part = 0
        while true {
            setScroll(scrollView, document: document, y: min(y, bottom))
            window.displayIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            try capture(window, to: folder.appendingPathComponent("\(name)-\(part).png"))
            part += 1
            guard y < bottom, part < 10 else { break }
            y += visible * 0.8
        }
        setScroll(scrollView, document: document, y: top)
    }

    private static func scrollDetail(of window: NSWindow, toFraction fraction: CGFloat) {
        guard let scrollView = detailScrollView(in: window), let document = scrollView.documentView else { return }
        let top = -scrollView.contentInsets.top
        let bottom = max(top, document.frame.height - scrollView.contentView.bounds.height)
        setScroll(scrollView, document: document, y: top + (bottom - top) * fraction)
    }

    /// Scrolls so that `y`, measured from the top of the content, is at the top of the view.
    private static func setScroll(_ scrollView: NSScrollView, document: NSView, y: CGFloat) {
        let flippedY = document.isFlipped ? y : document.frame.height - scrollView.contentView.bounds.height - y
        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: flippedY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// The page: of the scroll views reaching past the sidebar, the one with the tallest content.
    private static func detailScrollView(in window: NSWindow) -> NSScrollView? {
        guard let root = window.contentView else { return nil }
        var found: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scrollView = view as? NSScrollView,
               scrollView.convert(scrollView.bounds, to: nil).maxX > SettingsMetrics.sidebarWidth + 1 {
                found.append(scrollView)
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    /// The list of the open menu: the smallest scroll view as wide as the menu.
    private static func menuScrollView(in window: NSWindow, width: CGFloat) -> NSScrollView? {
        guard let root = window.contentView else { return nil }
        var found: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scrollView = view as? NSScrollView,
               abs(scrollView.convert(scrollView.bounds, to: nil).width - width) <= 2 {
                found.append(scrollView)
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return found.min { $0.frame.height < $1.frame.height }
    }

    /// A picture of one of this app's own windows, as the window server composites it.
    private static func capture(_ window: NSWindow, to url: URL) throws {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") else {
            throw Failure(description: "window capture unavailable")
        }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        // Include this window only; ignore its frame shadow; best resolution.
        guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), (1 << 0) | (1 << 3))?.takeRetainedValue() else {
            throw Failure(description: "window capture failed")
        }
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw Failure(description: "png encoding failed")
        }
        try data.write(to: url)
    }

    /// Verifies that the built app bundle provides distinct Light and Dark `deck.icon` renditions
    /// so About Settings and the sidebar About icon adapt cleanly to Dark Mode.
    private static func checkAppearanceAwareAppIcons() throws {
        guard let light = AppIconView.loadImage(isDark: false, pointSize: 128, displayScale: 2),
              let dark = AppIconView.loadImage(isDark: true, pointSize: 128, displayScale: 2) else {
            throw Failure(description: "AppIconView failed to load light or dark rendition")
        }
        guard let lightLuma = averageOpaqueLuminance(of: light),
              let darkLuma = averageOpaqueLuminance(of: dark) else {
            throw Failure(description: "could not sample AppIconView pixels")
        }
        guard AppIconAppearanceResolver.isDarkRenditionVisuallyDistinct(
            lightLuminance: lightLuma,
            darkLuminance: darkLuma
        ) else {
            throw Failure(
                description: String(
                    format: "Dark app icon is not visually distinct from Light (light=%.3f, dark=%.3f)",
                    lightLuma,
                    darkLuma
                )
            )
        }
    }

    private static func averageOpaqueLuminance(of image: NSImage) -> Double? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        var sum = 0.0
        var count = 0.0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
                if let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.5 {
                    sum += 0.299 * Double(color.redComponent)
                        + 0.587 * Double(color.greenComponent)
                        + 0.114 * Double(color.blueComponent)
                    count += 1
                }
            }
        }
        return count > 0 ? sum / count : nil
    }
}
#endif
