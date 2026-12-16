// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Process-local benchmark isolation. Debug builds only, and only when this
/// process sets `DECK_MEMOPT_ACTIVE_FILE` or `DECK_MEMOPT_STORAGE`. A leftover
/// active file is ignored on a normal launch. Never writes preferences.
#if DEBUG
enum MemOptIsolation {
    struct Active: Sendable {
        var storage: String
        var scenario: String
        var fixture: String
        var output: String
        var run: String
    }

    nonisolated private static let cachedActive: Active? = loadActive()

    nonisolated static var active: Active? { cachedActive }

    /// Whether the isolated history is protected. Nobody can prove who they are then.
    nonisolated(unsafe) static var isProtected = false
    nonisolated(unsafe) static var isRecoveryBackupEnabled = false

    /// A check's own window that holds the panel, so that the panel's keys work in it.
    nonisolated(unsafe) static weak var panelWindow: AnyObject?

    nonisolated private static func loadActive() -> Active? {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["DECK_MEMOPT_ACTIVE_FILE"], !path.isEmpty,
           let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let storage = object["storage"] as? String,
           !storage.isEmpty {
            return Active(
                storage: storage,
                scenario: object["scenario"] as? String ?? "suite",
                fixture: object["fixture"] as? String ?? "",
                output: object["output"] as? String ?? "",
                run: object["run"] as? String ?? "1"
            )
        }
        if let value = environment["DECK_MEMOPT_STORAGE"], !value.isEmpty {
            return Active(
                storage: value,
                scenario: environment["DECK_MEMOPT_SCENARIO"] ?? "suite",
                fixture: environment["DECK_MEMOPT_FIXTURE"] ?? "",
                output: environment["DECK_MEMOPT_OUTPUT"] ?? "",
                run: environment["DECK_MEMOPT_RUN"] ?? "1"
            )
        }
        return nil
    }

    nonisolated static var isRequested: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["DECK_MEMOPT_ACTIVE_FILE"] != nil || environment["DECK_MEMOPT_STORAGE"] != nil
    }

    nonisolated static var storageRoot: String? { cachedStorageRoot }

    nonisolated private static let cachedStorageRoot: String? = validateStorageRoot()

    nonisolated private static func validateStorageRoot() -> String? {
        guard let storage = active?.storage else { return nil }
        let root = URL(fileURLWithPath: storage, isDirectory: true).resolvingSymlinksInPath()
        let databases = root.appendingPathComponent("Deck", isDirectory: true)
        let directory = databases.resolvingSymlinksInPath()
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        guard root.path.hasPrefix(temporary + "/"), directory.path == databases.path else { return nil }
        return root.path
    }

    nonisolated static var isActive: Bool { storageRoot != nil }

    nonisolated static let isolatedDefaultsSuiteName: String? = PasteDeliveryGuardCore.isolatedPreferencesSuiteName(
        storageRoot: storageRoot,
        processIdentifier: ProcessInfo.processInfo.processIdentifier
    )

    nonisolated(unsafe) static let isolatedDefaults: UserDefaults? = {
        guard let suiteName = isolatedDefaultsSuiteName else { return nil }
        let defaults = UserDefaults(suiteName: suiteName)
        defaults?.removePersistentDomain(forName: suiteName)
        return defaults
    }()

    nonisolated static func cleanupIsolatedDefaults() {
        guard let suiteName = isolatedDefaultsSuiteName else { return }
        isolatedDefaults?.removePersistentDomain(forName: suiteName)
        CFPreferencesAppSynchronize(suiteName as CFString)
    }
}
#endif
