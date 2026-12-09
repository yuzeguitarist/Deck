// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// What a read of the stored AI memory key found.
nonisolated enum AIMemoryKeyRead: Sendable, Equatable {
    case found(Data)
    case notFound
    case failed(OSStatus)
}

/// Hands out the key that seals AI memories and context notes. A key is made only when
/// none is stored. Any other failed read, such as a refused or cancelled Keychain prompt,
/// leaves memory unavailable until Deck quits and the stored key untouched, so what it
/// sealed can be opened again later.
final class AIMemoryKeySource {
    private let read: () -> AIMemoryKeyRead
    private let save: (Data) -> Bool
    private let makeKey: () -> Data?
    private var isUnavailable = false

    init(
        read: @escaping () -> AIMemoryKeyRead,
        save: @escaping (Data) -> Bool,
        makeKey: @escaping () -> Data?
    ) {
        self.read = read
        self.save = save
        self.makeKey = makeKey
    }

    func key() -> Data? {
        guard !isUnavailable else { return nil }
        switch read() {
        case .found(let data):
            return data
        case .failed(let status):
            isUnavailable = true
            log.error("AIMemory: key unavailable until restart, keychain status=\(status)")
            return nil
        case .notFound:
            guard let data = makeKey(), save(data) else { return nil }
            return data
        }
    }
}
