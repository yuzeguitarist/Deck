// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Security

nonisolated extension DiagnosticsReport.Outcome {
    /// A retry policy can treat many failures alike. Keep the actual answer for diagnostics.
    init(keychain status: OSStatus) {
        switch status {
        case errSecSuccess: self = .success
        case errSecItemNotFound: self = .empty
        case errSecUserCanceled: self = .cancelled
        case errSecAuthFailed: self = .authenticationFailed
        case errSecInteractionNotAllowed: self = .interactionNotAllowed
        case errSecInteractionRequired: self = .interactionRequired
        case errSecDecode: self = .itemDecodeFailed
        case errSecInvalidKeychain: self = .keychainInvalid
        case errSecNoDefaultKeychain, errSecNoSuchKeychain: self = .keychainMissing
        case errSecNotAvailable: self = .keychainUnavailable
        case errSecMissingEntitlement: self = .missingEntitlement
        case errSecDuplicateItem: self = .duplicateItem
        case errSecUnimplemented: self = .unsupported
        default: self = .failed
        }
    }
}

nonisolated extension KeychainKeyItems {
    /// Observe only actual history-key operations. Pass the original answers through unchanged and
    /// never forward a key, stamp, item identifier or error description to the recorder.
    func reportingHistoryAccess() -> Self {
        @Sendable func read<Value>(
            _ operation: DiagnosticsReport.Operation, _ work: () -> KeychainAnswer<Value>
        ) -> KeychainAnswer<Value> {
            let measurement = Diagnostics.begin(operation)
            let answer = work()
            switch answer {
            case .found: measurement?.finish()
            case .missing: measurement?.finish(.empty)
            case .failed(let status): measurement?.finish(.init(keychain: status))
            }
            return answer
        }
        @Sendable func write(_ operation: DiagnosticsReport.Operation, _ work: () -> OSStatus) -> OSStatus {
            let measurement = Diagnostics.begin(operation)
            let status = work()
            measurement?.finish(.init(keychain: status))
            return status
        }

        return Self(
            stamp: { read(.historyKeyMetadata, stamp) },
            original: { read(.historyKeyOriginal, original) },
            addOriginal: { key in write(.historyKeyCreate) { addOriginal(key) } },
            own: { read(.historyKeyLocal, own) },
            ownMark: ownMark,
            saveOwn: { key, stamp in write(.historyKeySave) { saveOwn(key, stamp) } },
            removeOriginal: removeOriginal,
            removeOwn: removeOwn
        )
    }
}
