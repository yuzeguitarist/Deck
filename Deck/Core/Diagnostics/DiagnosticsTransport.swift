// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated struct DiagnosticsTransport: Sendable {
    let endpoint: URL

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    private struct Receipt: Decodable {
        let reportId: UUID
    }

    enum Result: Equatable {
        case accepted
        case rejected(Int)
    }

    @concurrent
    func send(_ report: DiagnosticsReport, token: String) async throws -> Result {
        try Task.checkCancellation()
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        request.setValue("Deck", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await Self.session.upload(for: request, from: JSONEncoder().encode(report))
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { return .rejected(http.statusCode) }
        guard try JSONDecoder().decode(Receipt.self, from: data).reportId == report.reportId else {
            throw URLError(.badServerResponse)
        }
        return .accepted
    }
}
