// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import LocalAuthentication
import CryptoKit
import os.lock

final class SecurityService {
    static let shared = SecurityService()

    /// The Keychain could not be read, for example while it is locked. That may go away.
    nonisolated struct KeychainUnavailable: Error {
        let status: OSStatus
    }

    private nonisolated enum BackgroundCrypto {
        static let keychainService = "com.deck.encryption"
        static let keychainAccount = "master-key"

        private enum BackgroundKeychainLoadResult {
            case success(Data)
            case notFound
            case failure(OSStatus)
        }

        private struct Cache {
            var entry: (key: SymmetricKey, readAt: TimeInterval)?
            /// Counts the times the key was forgotten, so that a read begun before is not kept after.
            var generation: UInt64 = 0
        }

        /// The key as last read from the Keychain, kept for a minute like the service's own copy, so that
        /// a burst of thumbnails or blobs does not ask the Keychain for every one.
        private static let cache = OSAllocatedUnfairLock(initialState: Cache())
        private static let cacheLifetime: TimeInterval = 60

        static func currentKey() -> SymmetricKey? {
            let now = ProcessInfo.processInfo.systemUptime
            let (cached, generation) = cache.withLock { ($0.entry, $0.generation) }
            if let cached, now - cached.readAt < cacheLifetime { return cached.key }
            guard case .success(let keyData) = loadKeyFromKeychain() else {
                return nil
            }
            let key = SymmetricKey(data: keyData)
            cache.withLock { if $0.generation == generation { $0.entry = (key, now) } }
            return key
        }

        static func forgetKey() {
            cache.withLock {
                $0.entry = nil
                $0.generation &+= 1
            }
        }

        /// Nil only when the Keychain has no key.
        static func storedKey() throws -> SymmetricKey? {
            switch loadKeyFromKeychain() {
            case .success(let keyData): return SymmetricKey(data: keyData)
            case .notFound: return nil
            case .failure(let status): throw KeychainUnavailable(status: status)
            }
        }

        private static func loadKeyFromKeychain() -> BackgroundKeychainLoadResult {
            #if DEBUG
            if MemOptIsolation.isActive {
                do {
                    if let keyData = try IsolatedKeychain.read("history") {
                        return .success(keyData)
                    }
                    return .notFound
                } catch {
                    return .failure(errSecInteractionNotAllowed)
                }
            }
            #endif
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]

            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess {
                guard let keyData = result as? Data else {
                    return .failure(errSecInternalError)
                }
                return .success(keyData)
            }
            if status == errSecItemNotFound {
                return .notFound
            }
            return .failure(status)
        }

        private static let keychainCreateLock = NSLock()

        static func currentOrCreateKey() -> SymmetricKey? {
            if let key = currentKey() { return key }
            return keychainCreateLock.withLock {
                if let key = currentKey() { return key }
                switch loadKeyFromKeychain() {
                case .success(let keyData):
                    return SymmetricKey(data: keyData)
                case .notFound:
                    break
                case .failure(let status):
                    log.error("BackgroundCrypto: failed to load encryption key from Keychain: \(status)")
                    return nil
                }

                let key = SymmetricKey(size: .bits256)
                let keyData = key.withUnsafeBytes { Data($0) }
                switch addKeyAtomicallyToKeychain(keyData) {
                case .added:
                    return key
                case .duplicate:
                    if case .success(let existing) = loadKeyFromKeychain() {
                        return SymmetricKey(data: existing)
                    }
                    return nil
                case .failed:
                    return nil
                }
            }
        }

        enum AtomicAddResult {
            case added
            case duplicate
            case failed
        }

        /// Atomic first-time Keychain insert without deleting any concurrently created key (S16).
        static func addKeyAtomicallyToKeychain(_ keyData: Data) -> AtomicAddResult {
            forgetKey()
            defer { forgetKey() }

            #if DEBUG
            if MemOptIsolation.isActive {
                do {
                    if try IsolatedKeychain.read("history") != nil {
                        return .duplicate
                    }
                    IsolatedKeychain["history"] = keyData
                    return .added
                } catch {
                    return .failed
                }
            }
            #endif

            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecValueData as String: keyData,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ]

            let status = SecItemAdd(query as CFDictionary, nil)
            if status == errSecSuccess { return .added }
            if status == errSecDuplicateItem { return .duplicate }

            let fallbackQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecValueData as String: keyData
            ]
            let fallbackStatus = SecItemAdd(fallbackQuery as CFDictionary, nil)
            if fallbackStatus == errSecSuccess { return .added }
            if fallbackStatus == errSecDuplicateItem { return .duplicate }
            log.error("BackgroundCrypto: failed to atomically add encryption key: \(status) / fallback: \(fallbackStatus)")
            return .failed
        }

        static func encryptSilently(_ data: Data) -> Data? {
            guard let key = currentOrCreateKey() else { return nil }
            do {
                return try AES.GCM.seal(data, using: key).combined
            } catch {
                return nil
            }
        }

        static func decryptSilently(_ encryptedData: Data) -> Data? {
            guard let key = currentKey() else { return nil }
            do {
                let sealedBox = try AES.GCM.SealedBox(combined: encryptedData)
                return try AES.GCM.open(sealedBox, using: key)
            } catch {
                return nil
            }
        }
    }
    
    private nonisolated static let authenticationResets = OSAllocatedUnfairLock(initialState: UInt64(0))

    nonisolated static var authenticationResetGeneration: UInt64 {
        authenticationResets.withLock { $0 }
    }

    private let context = LAContext()
    private var isAuthenticated = false
    private var lastAuthTime: Date?
    private let authTimeout: TimeInterval = 300 // 5 minutes

    /// Cache the resolved encryption key in memory to avoid hitting Keychain on every encrypt/decrypt.
    /// Keep the TTL short to limit how long key material lives in RAM.
    private let encryptionKeyCacheTTL: TimeInterval = 60
    private let encryptionKeyLock = NSLock()
    private var cachedEncryptionKey: SymmetricKey?
    private var cachedEncryptionKeyLastAccess: Date?
    private var sessionLockObservers: [NSObjectProtocol] = []
    private var distributedLockObserver: NSObjectProtocol?

    private init() {
        registerSessionLockObservers()
    }

    /// Immediately clears cached biometric auth and in-memory key material when macOS locks,
    /// sleeps, or switches away from the active user session (CLI-16 / S03).
    private func registerSessionLockObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let workspaceNotifications: [NSNotification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.willSleepNotification
        ]
        for name in workspaceNotifications {
            let observer = workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.resetAuthentication()
                }
            }
            sessionLockObservers.append(observer)
        }
        distributedLockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resetAuthentication()
            }
        }
    }

    /// The key from the Keychain, off the main thread. Nil only when the Keychain has none; throws when it
    /// cannot be read now.
    nonisolated static func storedKey() throws -> SymmetricKey? {
        #if DEBUG
        if MemOptIsolation.isActive { return try IsolatedKeychain.read("history").map { SymmetricKey(data: $0) } }
        #endif
        return try BackgroundCrypto.storedKey()
    }

    nonisolated static func backgroundDecryptSilently(_ encryptedData: Data) -> Data? {
        BackgroundCrypto.decryptSilently(encryptedData)
    }

    nonisolated static func backgroundEncryptSilently(_ data: Data) -> Data? {
        BackgroundCrypto.encryptSilently(data)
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
    
    private let keychainService = "com.deck.encryption"
    private let keychainAccount = "master-key"

    // MARK: - In-Memory Key Cache
    private func cachedKeyIfValid(now: Date = Date(), refreshAccess: Bool = true) -> SymmetricKey? {
        encryptionKeyLock.lock()
        defer { encryptionKeyLock.unlock() }
        guard let key = cachedEncryptionKey,
              let lastAccess = cachedEncryptionKeyLastAccess,
              now.timeIntervalSince(lastAccess) < encryptionKeyCacheTTL else {
            return nil
        }
        // Touch access time so bursts of encrypt/decrypt keep the key warm.
        if refreshAccess { cachedEncryptionKeyLastAccess = now }
        return key
    }

    nonisolated static func loadSearchKey() async -> SymmetricKey? {
        guard !Task.isCancelled else { return nil }
        if let key = await shared.cachedKeyIfValid(refreshAccess: false) { return key }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: BackgroundCrypto.currentKey())
            }
        }
    }

    func loadPresentationKey() async -> SymmetricKey? {
        if let key = cachedKeyIfValid() { return key }
        let scope = DeckSQLManager.shared.encryptedSearchCache.scope
        guard let key = await Self.loadSearchKey(), !Task.isCancelled,
              DeckSQLManager.shared.encryptedSearchCache.scope == scope else { return nil }
        if let cached = cachedKeyIfValid() { return cached }
        cacheKey(key)
        return key
    }

    func existingEncryptionKey() -> SymmetricKey? {
        if let key = cachedKeyIfValid() { return key }
        guard let key = BackgroundCrypto.currentKey() else { return nil }
        cacheKey(key)
        return key
    }

    private func cacheKey(_ key: SymmetricKey, now: Date = Date()) {
        encryptionKeyLock.lock()
        cachedEncryptionKey = key
        cachedEncryptionKeyLastAccess = now
        encryptionKeyLock.unlock()
    }

    private func clearCachedEncryptionKey() {
        encryptionKeyLock.lock()
        cachedEncryptionKey = nil
        cachedEncryptionKeyLastAccess = nil
        encryptionKeyLock.unlock()
        BackgroundCrypto.forgetKey()
        DeckSQLManager.shared.encryptedSearchCache.invalidate(revokingScope: true)
    }
    
    func getOrCreateEncryptionKey() -> SymmetricKey? {
        if let cached = cachedKeyIfValid() {
            return cached
        }
        guard let key = BackgroundCrypto.currentOrCreateKey() else {
            return nil
        }
        cacheKey(key)
        return key
    }

    func deleteEncryptionKey() {
        #if DEBUG
        if MemOptIsolation.isActive {
            IsolatedKeychain["history"] = nil
            clearCachedEncryptionKey()
            return
        }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
        clearCachedEncryptionKey()
    }
    
    // MARK: - Data Encryption/Decryption
    
    private func encryptInternal(_ data: Data) -> Data? {
        guard let key = getOrCreateEncryptionKey() else {
            log.error("No encryption key available")
            return nil
        }
        
        return encrypt(data, using: key)
    }

    func encrypt(_ data: Data) -> Data? {
        encryptInternal(data)
    }

    /// Async overload to support call sites that already use `await SecurityService.shared.encrypt(...)`.
    /// Implementation is still synchronous, but this avoids Swift Concurrency warnings.
    func encrypt(_ data: Data) async -> Data? {
        encryptInternal(data)
    }
    
    private func decryptInternal(_ encryptedData: Data) -> Data? {
        guard let key = existingEncryptionKey() else {
            log.error("No encryption key available for decryption")
            return nil
        }
        
        return decrypt(encryptedData, using: key)
    }

    func decrypt(_ encryptedData: Data) -> Data? {
        decryptInternal(encryptedData)
    }

    /// Async overload to support call sites that already use `await SecurityService.shared.decrypt(...)`.
    /// Implementation is still synchronous, but this avoids Swift Concurrency warnings.
    func decrypt(_ encryptedData: Data) async -> Data? {
        decryptInternal(encryptedData)
    }

    func decryptSilently(_ encryptedData: Data) -> Data? {
        guard let key = existingEncryptionKey() else {
            return nil
        }
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: encryptedData)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            return nil
        }
    }

    nonisolated func encrypt(_ data: Data, using key: SymmetricKey) -> Data? {
        Self.encryptWithKey(data, using: key)
    }

    nonisolated func decrypt(_ encryptedData: Data, using key: SymmetricKey) -> Data? {
        Self.decryptWithKey(encryptedData, using: key)
    }
}
