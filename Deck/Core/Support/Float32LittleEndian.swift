// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Little-endian IEEE-754 binary32 bytes. Matches the previous per-element
/// `bitPattern.littleEndian` encoding on this platform.
nonisolated enum Float32LittleEndian {
    static func bytes(_ vector: [Float]) -> [UInt8] {
        #if _endian(little)
        return vector.withUnsafeBytes { Array($0) }
        #else
        return vector.flatMap { value in
            var bits = value.bitPattern.littleEndian
            return withUnsafeBytes(of: &bits) { Array($0) }
        }
        #endif
    }
}
