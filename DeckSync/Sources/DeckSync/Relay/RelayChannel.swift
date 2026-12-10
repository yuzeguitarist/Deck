// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A way for messages between devices. They may come twice, late and in any order.
public protocol RelayChannel: Sendable {
    func send(_ message: RelayMessage) async throws
}

/// How often a device looks for messages. A notification may shorten the wait.
public enum RelayPace: Sendable, Equatable {
    /// Somebody looks at the screen and waits.
    case live
    /// Something may come.
    case watch
    case off

    var interval: Duration? {
        switch self {
        case .live: .milliseconds(700)
        case .watch: .seconds(20)
        case .off: nil
        }
    }
}

/// Lets a message through once, whichever ways it took.
public struct RelayFilter: Sendable {
    private var seen: Set<String> = []
    private var order: [String] = []

    public init() {}

    public mutating func isNew(_ message: RelayMessage) -> Bool {
        let key = switch message.body {
        case .report(let report): "\(report.request)#\(report.revision)"
        default: message.id
        }
        guard seen.insert(key).inserted else { return false }
        order.append(key)
        if order.count > 2000 { seen.remove(order.removeFirst()) }
        return true
    }
}
