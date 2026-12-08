// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Opens the connection to a service while the message is still being written. Looking up the name and
/// agreeing on the encryption takes a few round trips, which the answer then does not wait for.
enum AIConnection {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var opened: [String: Date] = [:]
    /// Services close a connection that nothing goes through after a minute or more.
    private static let lifetime: TimeInterval = 50

    static func open(to url: URL?, session: URLSession) async {
        guard let url, url.scheme == "https", let host = url.host, let root = URL(string: "/", relativeTo: url) else { return }
        let isOpen = lock.withLock {
            let isOpen = opened[host].map { -$0.timeIntervalSinceNow < lifetime } ?? false
            if !isOpen { opened[host] = Date() }
            return isOpen
        }
        guard !isOpen else { return }
        var request = URLRequest(url: root.absoluteURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        // The response is ignored.
        _ = try? await session.data(for: request)
    }
}
