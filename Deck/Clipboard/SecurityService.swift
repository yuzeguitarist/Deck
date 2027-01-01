// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import LocalAuthentication
import CryptoKit
import os.lock

@Observable
final class SecurityService {
    static let shared = SecurityService()

    /// The key of the history. Only loading it may bring up a question of macOS, and what loads it suspends.
    nonisolated static let historyKey = KeychainKeySource(items: historyItems.reportingHistoryAccess())

    private nonisolated static var historyItems: KeychainKeyItems {
        #if DEBUG
        if MemOptIsolation.isActive { return .isolated("history") }
        #endif
        return .loginKeychain(service: "com.deck.encryption", account: "master-key")
    }

    /// The key of the passphrase for hidden messages.
    nonisolated static let passphraseKey: KeychainKeySource = {
        #if DEBUG
        if MemOptIsolation.isActive { return KeychainKeySource(items: .isolated("steganography")) }
        #endif
        return KeychainKeySource(items: .loginKeychain(service: "com.deck.steganography", account: "shared-key"))
    }()

    private nonisolated static let authenticationResets = OSAllocatedUnfairLock(initialState: UInt64(0))

    nonisolated static var authenticationResetGeneration: UInt64 {
        authenticationResets.withLock { $0 }
    }

    /// For the panel: security mode is on, but the person or macOS does not let Deck have its key.
    private(set) var needsAccess = false

    private let context = LAContext()
    private var isAuthenticated = false
    private var lastAuthTime: Date?
    private let authTimeout: TimeInterval = 300 // 5 minutes

    private var sessionLockObservers: [NSObjectProtocol] = []
    private var forgetting: Task<Void, Never>?

    private init() {
        registerSessionLockObservers()
    }

    /// Immediately clears cached biometric auth and in-memory key material when macOS locks,
    /// sleeps, or switches away from the active user session (CLI-16 / S03). The key is there again when the person is.
    private func registerSessionLockObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let lock: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in self?.lock() }
        }
        let unlock: @Sendable (Notification) -> Void = { [weak self] notification in
            // The displays also wake to show the lock screen.
            if notification.name == NSWorkspace.screensDidWakeNotification,
               let session = CGSessionCopyCurrentDictionary() as? [String: Any],
               session["CGSSessionScreenIsLocked"] as? Bool == true { return }
            Task { @MainActor [weak self] in
                self?.forgetting?.cancel()
                _ = await Self.prepareKey()
            }
        }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification] {
            sessionLockObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main, using: lock))
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            sessionLockObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main, using: unlock))
        }
        sessionLockObservers += [
            distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: lock),
            distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main, using: unlock)
        ]
    }

    private func lock() {
        DeckDataStore.shared.panelEdits.discardUndo()
        resetAuthentication()
        forgetting?.cancel()
        // Copies and sync go on and need the keys now and then.
        forgetting = Task { [weak self] in
            while (try? await Task.sleep(for: .seconds(60), tolerance: .seconds(30))) != nil { self?.clearCachedEncryptionKey() }
        }
    }

    nonisolated static func encryptWithKey(_ data: Data, using key: SymmetricKey) -> Data? {
        do {
            let sealedBox = try AES.GCM.seal(data, using: key)
            return sealedBox.combined
        } catch {
            log.error("Encryption failed: \(error)")
            return nil
        }
    }

    nonisolated static func decryptWithKey(_ encryptedData: Data, using key: SymmetricKey) -> Data? {
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: encryptedData)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            log.error("Decryption failed: \(error)")
            return nil
        }
    }

    nonisolated static func decryptWithKeySilently(_ encryptedData: Data, using key: SymmetricKey) -> Data? {
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: encryptedData)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            return nil
        }
    }
    
    // MARK: - Touch ID Authentication
    
    var canUseBiometrics: Bool {
        var error: NSError?
        let canEvaluate = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        return canEvaluate
    }
    
    var biometricType: String {
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .touchID:
            return "Touch ID"
        case .faceID:
            return "Face ID"
        case .opticID:
            return "Optic ID"
        case .none:
            return NSLocalizedString("生物识别", comment: "Biometrics")
        @unknown default:
            return NSLocalizedString("生物识别", comment: "Biometrics")
        }
    }
    
    /// Whether the person proved who they are within the timeout. Never when they want to do it every time.
    var isRecentlyAuthenticated: Bool {
        guard !DeckUserDefaults.authEveryTime, isAuthenticated, let lastAuthTime else { return false }
        return Date().timeIntervalSince(lastAuthTime) < authTimeout
    }

    #if DEBUG
    /// Stands in for the prompt of macOS in an isolated run.
    static var isolatedAuthentication: () async -> Bool = { false }
    #endif

    func authenticate(
        reason: String = NSLocalizedString("验证身份以访问剪贴板历史", comment: "Authenticate to access clipboard history"),
        allowCached: Bool = true
    ) async -> Bool {
        #if DEBUG
        if MemOptIsolation.isActive { return await Self.isolatedAuthentication() }
        #endif
        if allowCached, isRecentlyAuthenticated { return true }

        let generation = Self.authenticationResetGeneration
        let context = LAContext()
        context.localizedCancelTitle = NSLocalizedString("取消", comment: "Cancel")

        var error: NSError?
        let ok: Bool
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            ok = await evaluate(policy: .deviceOwnerAuthenticationWithBiometrics, reason: reason, context: context)
        } else if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            ok = await evaluate(policy: .deviceOwnerAuthentication, reason: reason, context: context)
        } else {
            await log.warn("Authentication not available: \(error?.localizedDescription ?? "unknown")")
            return false
        }
        guard generation == Self.authenticationResetGeneration else { return false }
        // When a caller requires fresh authentication (e.g. external deck://paste) while Security Mode is off,
        // avoid priming the shared 5-minute auth window for unrelated future external actions (D14).
        if !allowCached && !DeckUserDefaults.securityModeEnabled {
            isAuthenticated = false
            lastAuthTime = nil
        }
        return ok
    }
    
    func resetAuthentication() {
        Self.authenticationResets.withLock { $0 &+= 1 }
        isAuthenticated = false
        lastAuthTime = nil
        // Reduce lifetime of key material in memory when user is no longer authenticated.
        clearCachedEncryptionKey()
    }

    private func evaluate(policy: LAPolicy, reason: String, context: LAContext) async -> Bool {
        let generation = Self.authenticationResetGeneration
        do {
            let success = try await context.evaluatePolicy(policy, localizedReason: reason)
            guard generation == Self.authenticationResetGeneration else { return false }

            if success {
                isAuthenticated = true
                lastAuthTime = Date()
            }

            return success
        } catch {
            await log.warn("Authentication failed: \(error.localizedDescription)")
            return false
        }
    }
    
    // MARK: - Key of the History

    nonisolated static func loadKey() async -> SymmetricKey? {
        try? await historyKey.load().get()
    }

    /// What saves something in the history starts with this. Nil if security mode is on and Deck may not have the key: then nothing
    /// is saved. Makes a key only if the Keychain has none at all.
    ///
    /// The key is in the memory as well until the caller suspends again, for items that load their parts without suspending.
    static func prepareKey() async -> HistoryCipher? {
        guard DeckUserDefaults.securityModeEnabled else { return HistoryCipher(key: nil) }
        let access = Diagnostics.begin(.historyKeyAccess)
        let wasSuppressed = access != nil && historyKey.isRefused
        defer { updateAccess() }
        while let key = try? await historyKey.load(creating: true).get() {
            // The screen may lock before the caller goes on.
            if historyKey.key != nil {
                access?.finish()
                return HistoryCipher(key: key)
            }
        }
        access?.finish(wasSuppressed ? .retrySuppressed : .keyUnavailable)
        return nil
    }

    private static func updateAccess() {
        if shared.needsAccess != isHistoryLocked { shared.needsAccess = isHistoryLocked }
    }

    /// The person does something that needs the key, so macOS may ask once more after a refusal.
    static func requestKey(creating: Bool = false) async -> SymmetricKey? {
        historyKey.askAgain()
        defer { updateAccess() }
        return try? await historyKey.load(creating: creating).get()
    }

    /// Security mode is on, but there is no access to its key.
    nonisolated static var isHistoryLocked: Bool {
        DeckUserDefaults.securityModeEnabled && historyKey.key == nil
    }

    private func clearCachedEncryptionKey() {
        Self.historyKey.forget()
        Self.passphraseKey.forget()
        DeckSQLManager.shared.encryptedSearchCache.invalidate(revokingScope: true)
    }

    /// False if macOS does not let Deck delete the key that an older version made.
    func deleteEncryptionKey() async -> Bool {
        defer { clearCachedEncryptionKey() }
        return await Self.historyKey.remove()
    }

    // MARK: - Data Encryption/Decryption

    nonisolated func encrypt(_ data: Data, using key: SymmetricKey) -> Data? {
        Self.encryptWithKey(data, using: key)
    }

    nonisolated func decrypt(_ encryptedData: Data, using key: SymmetricKey) -> Data? {
        Self.decryptWithKey(encryptedData, using: key)
    }
}
