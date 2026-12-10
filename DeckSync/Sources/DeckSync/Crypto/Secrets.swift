// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import DeckPQ
import Foundation
import Security

/// Bytes that are overwritten when nobody needs them any more.
final class SecretBytes: @unchecked Sendable {
    private let bytes: UnsafeMutableRawBufferPointer

    /// - Parameter fill: Writes the secret.
    init(count: Int, _ fill: (UnsafeMutablePointer<UInt8>) throws -> Void) rethrows {
        bytes = .allocate(byteCount: count, alignment: 16)
        bytes.initializeMemory(as: UInt8.self, repeating: 0)
        try fill(bytes.baseAddress!.assumingMemoryBound(to: UInt8.self))
    }

    convenience init(_ data: Data) {
        self.init(count: data.count) { target in data.copyBytes(to: target, count: data.count) }
    }

    /// From the random number generator of the system, and from nowhere else.
    static func random(_ count: Int) throws -> SecretBytes {
        try SecretBytes(count: count) { target in
            guard SecRandomCopyBytes(kSecRandomDefault, count, target) == errSecSuccess else { throw CryptoError.noRandomNumbers }
        }
    }

    deinit {
        deckpq_clear(bytes.baseAddress, bytes.count)
        bytes.deallocate()
    }

    var pointer: UnsafePointer<UInt8> { UnsafePointer(bytes.baseAddress!.assumingMemoryBound(to: UInt8.self)) }
    var count: Int { bytes.count }
    var data: Data { Data(bytes) }
    var key: SymmetricKey { SymmetricKey(data: UnsafeRawBufferPointer(bytes)) }
}

enum CryptoError: Error, Equatable {
    case noRandomNumbers
    case malformed
    case rejected
    /// Made with something that this version of Deck does not know or no longer takes.
    case refused(SuiteID)
    case unavailable
}

extension Data {
    static func random(_ count: Int) throws -> Data { try SecretBytes.random(count).data }

    mutating func append(_ value: UInt16) { append(contentsOf: [UInt8(value >> 8), UInt8(truncatingIfNeeded: value)]) }

    /// The pointer is valid only inside the closure, also for empty data.
    func withPointer<T>(_ body: (UnsafePointer<UInt8>) throws -> T) rethrows -> T {
        try withUnsafeBytes { bytes in
            var empty: UInt8 = 0
            guard let base = bytes.baseAddress else { return try withUnsafePointer(to: &empty, body) }
            return try body(base.assumingMemoryBound(to: UInt8.self))
        }
    }

    /// Filled by a function in C that returns 0 when it succeeds.
    init(count: Int, _ fill: (UnsafeMutablePointer<UInt8>) throws -> Int32) throws {
        self.init(count: count)
        let status = try withUnsafeMutableBytes { try fill($0.baseAddress!.assumingMemoryBound(to: UInt8.self)) }
        guard status == 0 else { throw CryptoError.rejected }
    }
}
