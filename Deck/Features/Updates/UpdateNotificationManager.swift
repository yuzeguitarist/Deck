// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import UserNotifications

@MainActor
final class UpdateNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UpdateNotificationManager()

    /// Whether the person clicked one of Deck's notifications within the last second. Each click answers once, because it reopens
    /// Deck once.
    func takeClick() -> Bool {
        defer { lastClick = nil }
        return lastClick.map { $0.duration(to: .now) < .seconds(1) } ?? false
    }
    var lastClick: ContinuousClock.Instant?

    private let center = UNUserNotificationCenter.current()
    private let categoryId = "deck.update.available"
    private let notificationId = "deck.update.available.notification"
    private var hasStarted = false

    private override init() {
        super.init()
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        let category = UNNotificationCategory(
            identifier: categoryId,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
        center.delegate = self
    }

    func postUpdateAvailable(_ update: UpdateInfo) {
        requestAuthorizationIfNeeded { [weak self] granted in
            guard let self, granted else { return }

            let content = UNMutableNotificationContent()
            content.title = String(
                format: NSLocalizedString("Deck 有新版本 %@", comment: "Update available notification title"),
                update.tag
            )
            content.body = NSLocalizedString("点击查看更新说明并安装", comment: "Update available notification body")
            content.sound = .default
            content.categoryIdentifier = self.categoryId
            content.userInfo = ["updateTag": update.tag]

            let request = UNNotificationRequest(
                identifier: self.notificationId,
                content: content,
                trigger: nil
            )

            self.center.add(request)
        }
    }

    private func requestAuthorizationIfNeeded(_ completion: @escaping (Bool) -> Void) {
        let completionBox = UncheckedSendable(completion)
        center.getNotificationSettings { settings in
            let authorizationStatus = settings.authorizationStatus
            Task { @MainActor in
                switch authorizationStatus {
                case .authorized, .provisional, .ephemeral:
                    completionBox.value(true)
                case .notDetermined:
                    let granted = (try? await UNUserNotificationCenter.current()
                        .requestAuthorization(options: [.alert, .sound])) ?? false
                    completionBox.value(granted)
                case .denied:
                    completionBox.value(false)
                @unknown default:
                    completionBox.value(false)
                }
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        lastClick = .now
        if response.notification.request.content.categoryIdentifier == categoryId {
            UpdateCoordinator.shared.handleUpdateNotificationTapped()
        }
    }
}
