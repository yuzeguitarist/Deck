// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

@MainActor
final class UpdateCoordinator {
    static let shared = UpdateCoordinator()

    private var dailyTimer: Timer?
    private var hasStarted = false
    private let beijingCheckHours = [4, 12, 20]
    private let dailyCheckJitterWindow: TimeInterval = 30 * 60
    private let dailyCheckJitterSeedKey = "deck.update.dailyCheckJitterSeed"

    private init() {}

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        scheduleDailyCheck()
    }

    func handleSettingsOpened() {
        Task { @MainActor in
            let cached = UpdateService.shared.availableUpdate
            if let update = await UpdateService.shared.checkForUpdates(trigger: .settings) {
                UpdatePromptWindowController.shared.show(update: update)
            } else if let cached {
                UpdatePromptWindowController.shared.show(update: cached)
            }
        }
    }

    func handleUpdateNotificationTapped() {
        Task { @MainActor in
            if let update = UpdateService.shared.availableUpdate {
                UpdatePromptWindowController.shared.show(update: update)
                return
            }

            if let update = await UpdateService.shared.checkForUpdates(trigger: .settings) {
                UpdatePromptWindowController.shared.show(update: update)
            }
        }
    }

    private func scheduleDailyCheck() {
        dailyTimer?.invalidate()

        let now = Date()
        let schedule = UpdateCheckSchedule(
            checkHours: beijingCheckHours,
            jitterWindow: dailyCheckJitterWindow,
            jitterSeed: dailyCheckJitterSeed()
        )
        let next = schedule.nextCheckTime(from: now)
        let interval = max(5, next.timeIntervalSince(now))

        dailyTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runDailyCheck()
            }
        }
        dailyTimer?.tolerance = 120
    }

    private func runDailyCheck() {
        Task { @MainActor in
            if let update = await UpdateService.shared.checkForUpdates(trigger: .daily) {
                UpdateNotificationManager.shared.postUpdateAvailable(update)
            }
            scheduleDailyCheck()
        }
    }

    private func dailyCheckJitterSeed() -> UInt64 {
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: dailyCheckJitterSeedKey),
           let seed = UInt64(stored),
           seed != 0 {
            return seed
        }

        let seed = UInt64.random(in: 1...UInt64.max)
        defaults.set(String(seed), forKey: dailyCheckJitterSeedKey)
        return seed
    }
}

struct UpdateCheckSchedule {
    private let checkHours: [Int]
    private let jitterWindow: TimeInterval
    private let jitterSeed: UInt64
    private let timeZoneIdentifier: String

    init(
        checkHours: [Int],
        jitterWindow: TimeInterval,
        jitterSeed: UInt64,
        timeZoneIdentifier: String = "Asia/Shanghai"
    ) {
        self.checkHours = Array(Set(checkHours)).filter { (0...23).contains($0) }.sorted()
        self.jitterWindow = max(0, jitterWindow)
        self.jitterSeed = jitterSeed
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    func nextCheckTime(from date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .current

        let dayStart = calendar.startOfDay(for: date)
        var candidates: [Date] = []

        // Look at today's remaining jittered windows first. If the app starts inside
        // a 30-minute spread window, only clients whose own stable slot is still in
        // the future will check; missed slots are not caught up in a thundering herd.
        for dayOffset in 0...2 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: dayStart) else {
                continue
            }

            for hour in checkHours {
                guard let anchor = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) else {
                    continue
                }

                let jittered = anchor.addingTimeInterval(jitterDelay(for: anchor, calendar: calendar))
                if jittered >= date {
                    candidates.append(jittered)
                }
            }
        }

        if let next = candidates.min() {
            return next
        }

        return date.addingTimeInterval(8 * 60 * 60)
    }

    private func jitterDelay(for anchor: Date, calendar: Calendar) -> TimeInterval {
        let seconds = Int(jitterWindow.rounded(.down))
        guard seconds > 0 else { return 0 }

        let slotKey = Self.slotKey(for: anchor, calendar: calendar)
        let mixed = Self.splitMix64(jitterSeed ^ slotKey)
        return TimeInterval(mixed % UInt64(seconds))
    }

    private static func slotKey(for anchor: Date, calendar: Calendar) -> UInt64 {
        let components = calendar.dateComponents([.year, .month, .day, .hour], from: anchor)
        let year = UInt64(max(0, components.year ?? 0))
        let month = UInt64(max(0, components.month ?? 0))
        let day = UInt64(max(0, components.day ?? 0))
        let hour = UInt64(max(0, components.hour ?? 0))
        return (((year &* 100) &+ month) &* 100 &+ day) &* 100 &+ hour
    }

    private static func splitMix64(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
