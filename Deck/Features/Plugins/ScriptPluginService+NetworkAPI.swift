// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

private nonisolated final class StreamingPluginFetchDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBytes: Int
    private let lock = NSLock()
    private var buffer = Data()
    private var httpResponse: HTTPURLResponse?
    private var failure: String?
    private var completed = false
    private let semaphore = DispatchSemaphore(value: 0)

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              !(response.url?.scheme?.lowercased() == "https" && scheme != "https"),
              DeckOutboundNetworkPolicy.rejectionReason(for: url) == nil else {
            lock.withLock {
                failure = NSLocalizedString("不允许重定向到本机或内网地址", comment: "Script plugin fetch error: blocked redirect")
            }
            completionHandler(nil)
            return
        }
        var sanitized = request
        if response.url?.host?.lowercased() != url.host?.lowercased()
            || response.url?.scheme?.lowercased() != scheme
            || response.url?.port != url.port {
            for header in ["Authorization", "Proxy-Authorization", "Cookie", "X-Api-Key", "Api-Key"] {
                sanitized.setValue(nil, forHTTPHeaderField: header)
            }
        }
        completionHandler(sanitized)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            lock.withLock { httpResponse = http }
        }
        if response.expectedContentLength > Int64(maxBytes) {
            lock.withLock { failure = "Response too large" }
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let exceeded: Bool = lock.withLock {
            if buffer.count + data.count > maxBytes {
                failure = "Response too large"
                buffer.removeAll(keepingCapacity: false)
                return true
            }
            buffer.append(data)
            return false
        }
        if exceeded {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock {
            if failure == nil, let error {
                failure = error.localizedDescription
            }
            completed = true
        }
        semaphore.signal()
    }

    func wait(timeout: TimeInterval, executionState: ScriptPluginService.ExecutionState, task: URLSessionDataTask) -> (
        status: Int,
        statusText: String,
        body: String?,
        error: String?
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        let checkInterval: TimeInterval = 0.25
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                task.cancel()
                return (0, "", nil, "Request timeout")
            }
            if semaphore.wait(timeout: .now() + min(checkInterval, remaining)) == .success {
                break
            }
            if executionState.isInterrupted() {
                task.cancel()
                return (0, "", nil, "Request cancelled")
            }
        }
        return lock.withLock {
            if let failure {
                return (0, "", nil, failure)
            }
            let status = httpResponse?.statusCode ?? 0
            let statusText = HTTPURLResponse.localizedString(forStatusCode: status)
            let body = String(data: buffer, encoding: .utf8) ?? ""
            return (status, statusText, body, nil)
        }
    }
}

nonisolated extension ScriptPluginService {
    // Network sandbox for scripts: avoid leaking cookies/cache and enforce streaming 2 MiB cap (CLI-05).
    static let maxFetchResponseBytes = 2 * 1024 * 1024

    func reloadNetworkAuthorizationCache() {
        let hashes = DeckUserDefaults.authorizedNetworkPluginHashes
        networkAuthCacheLock.lock()
        authorizedNetworkPluginHashesCache = hashes
        networkAuthCacheLock.unlock()
    }

    /// Strict hash-bound network authorization (D03 / CLI-04).
    /// Returns `false` if the script changed after authorization; never rebinds silently.
    func isNetworkAuthorized(pluginId: String, scriptHash: String?, ephemeralApprovedHash: String? = nil) -> Bool {
        networkAuthCacheLock.lock()
        let hashes = authorizedNetworkPluginHashesCache
        networkAuthCacheLock.unlock()
        return PluginPermissionPolicy.isNetworkAllowed(
            pluginId: pluginId,
            scriptHash: scriptHash,
            authorizedHashes: hashes,
            ephemeralApprovedHash: ephemeralApprovedHash
        )
    }

    func performSandboxedPluginFetch(
        urlString: String,
        method: String?,
        headers: [String: String]?,
        body: String?,
        pluginId: String,
        executionState: ExecutionState
    ) -> (status: Int, statusText: String, body: String?, error: String?) {
        if executionState.isInterrupted() {
            return (0, "", nil, "Script interrupted")
        }

        guard let url = URL(string: urlString) else {
            log.error("[JS \(pluginId)] Invalid URL")
            return (0, "", nil, "Invalid URL")
        }

        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            log.error("[JS \(pluginId)] Unsupported URL scheme")
            return (0, "", nil, "Only http/https URLs are allowed")
        }

        if let rejection = DeckOutboundNetworkPolicy.rejectionReason(for: url) {
            log.error("[JS \(pluginId)] Blocked local/private URL: \(rejection)")
            return (0, "", nil, NSLocalizedString("不允许访问本机或内网地址", comment: "Script plugin fetch error: blocked private network"))
        }

        var request = URLRequest(url: url)
        let maxWaitTime = max(1, min(10, TimeInterval(DeckUserDefaults.scriptTimeout)))
        request.timeoutInterval = maxWaitTime
        if let method, !method.isEmpty {
            request.httpMethod = method.uppercased()
        }
        if let headers {
            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        if let body {
            request.httpBody = Data(body.utf8)
        }

        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false

        let delegate = StreamingPluginFetchDelegate(maxBytes: Self.maxFetchResponseBytes)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let task = session.dataTask(with: request)
        task.resume()

        let result = delegate.wait(timeout: maxWaitTime, executionState: executionState, task: task)
        if let error = result.error {
            log.error("[JS \(pluginId)] Fetch failed: \(error)")
        }
        return result
    }

    // MARK: - Network Permission Management

    func authorizeNetworkPermission(for pluginId: String) {
        let scriptHash: String? = {
            pluginsLock.lock()
            defer { pluginsLock.unlock() }
            return pluginsById[pluginId]?.scriptHash
        }()
        DeckUserDefaults.authorizeNetworkPlugin(pluginId: pluginId, scriptHash: scriptHash)
        reloadNetworkAuthorizationCache()
        log.info("Authorized network permission for plugin: \(pluginId)")
    }

    func revokeNetworkPermission(for pluginId: String) {
        DeckUserDefaults.revokeNetworkPlugin(pluginId: pluginId)
        reloadNetworkAuthorizationCache()
        log.info("Revoked network permission for plugin: \(pluginId)")
    }
}
