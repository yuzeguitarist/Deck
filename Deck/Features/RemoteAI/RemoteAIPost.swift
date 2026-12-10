// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

/// Brings messages to the other devices: at once to those nearby, and to all through iCloud. Without
/// iCloud those that are away get them when they come back.
///
/// Reports of one request share a record there, so they are saved one after another, and a newer one
/// takes the place of those that wait. What cannot be saved is tried again.
actor RemoteAIPost {
    private let nearby: (any RelayChannel)?
    private let cloud: (any RelayChannel)?
    private let pause: Duration
    private let retry: Duration
    private static let longestRetry = Duration.seconds(60)
    /// Messages in iCloud are deleted after a day.
    private static let lifetime: TimeInterval = 24 * 3600

    private var newest: [String: RelayMessage] = [:]
    private var workers: [String: Task<Void, Never>] = [:]
    private var pauses: [String: Task<Void, Never>] = [:]
    /// How often a device came near.
    private var arrivals = 0

    init(nearby: (any RelayChannel)?, cloud: (any RelayChannel)?, pause: Duration = .milliseconds(900), retry: Duration = .seconds(2)) {
        self.nearby = nearby
        self.cloud = cloud
        self.pause = pause
        self.retry = retry
    }

    /// Returns when the message is on its way, and for the end of a request when it is in iCloud, or without
    /// iCloud with the other device.
    func send(_ message: RelayMessage) async {
        let (slot, isLast) = Self.slot(of: message)
        newest[slot] = message
        // It throws when the device is not nearby.
        let isThere = (try? await nearby?.send(message)) != nil
        if cloud == nil, isThere, newest[slot]?.id == message.id { newest[slot] = nil }
        if isLast { pauses[slot]?.cancel() }
        guard newest[slot] != nil else { return }
        let worker = workers[slot] ?? Task { await deliver(slot) }
        workers[slot] = worker
        if isLast { await worker.value }
    }

    /// A device has come near. It may leave again within seconds, so what waits for it is tried now. With iCloud
    /// nothing waits for the device, and the pauses are for iCloud.
    func hurry() {
        guard cloud == nil else { return }
        arrivals += 1
        pauses.values.forEach { $0.cancel() }
    }

    /// Sync ends or starts again. Only how a request ended is still worth sending.
    func stop() {
        newest = newest.filter { Self.slot(of: $0.value).isLast }
    }

    private func deliver(_ slot: String) async {
        var wait = retry
        while let message = newest[slot], message.sent.timeIntervalSinceNow > -Self.lifetime {
            let before = arrivals
            do {
                try await (cloud ?? nearby)?.send(message)
                if newest[slot]?.id == message.id { newest[slot] = nil }
                wait = retry
                if Self.slot(of: message).isLast { break }
                if newest[slot].map({ Self.slot(of: $0).isLast }) != true { await rest(pause, slot) }
            } catch {
                // A device that came near while this was tried gets it at once.
                guard arrivals == before else { continue }
                await rest(wait, slot)
                wait = min(wait * 2, Self.longestRetry)
            }
        }
        newest[slot] = nil
        workers[slot] = nil
    }

    private func rest(_ time: Duration, _ slot: String) async {
        let rest = Task { _ = try? await Task.sleep(for: time) }
        pauses[slot] = rest
        await rest.value
        pauses[slot] = nil
    }

    private static func slot(of message: RelayMessage) -> (name: String, isLast: Bool) {
        switch message.body {
        case .report(let report): (report.request, report.state.isFinal)
        case .desk: ("desk", false)
        default: (message.id, true)
        }
    }
}

extension RemoteAIService.Connection {
    /// - Parameter isNearby: Whether a device is connected directly.
    init(device: String, nearby: (any RelayChannel)?, cloud: (any RelayChannel)?, isNearby: @escaping (String) -> Bool, setPace: @escaping (RelayPace) -> Void) {
        let post = RemoteAIPost(nearby: nearby, cloud: cloud)
        self.init(device: device, isNearby: isNearby, setPace: setPace, send: { await post.send($0) }, hurry: { await post.hurry() }, close: { await post.stop() })
    }
}
