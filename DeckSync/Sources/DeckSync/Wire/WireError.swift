// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public enum WireError: Error, Equatable {
    case truncated
    case malformed
    case unsupported(version: UInt8)
}
