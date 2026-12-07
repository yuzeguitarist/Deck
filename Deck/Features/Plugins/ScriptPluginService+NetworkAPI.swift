// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import JavaScriptCore

private nonisolated final class PluginNetworkResponseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var responseData: Data?
    private var httpResponse: HTTPURLResponse?
    private var requestError: Error?

    func update(data: Data?, response: URLResponse?, error: Error?) {
        lock.lock()
        responseData = data
        httpResponse = response as? HTTPURLResponse
        requestError = error
        lock.unlock()
    }

    func snapshot() -> (data: Data?, response: HTTPURLResponse?, error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        return (responseData, httpResponse, requestError)
    }
}

nonisolated extension ScriptPluginService {
    // Network sandbox for scripts: avoid leaking cookies/cache from the main app and limit response size.
    private static let maxFetchResponseBytes = 2 * 1024 * 1024  // 2 MB

    private static let pluginNetworkSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: DeckOutboundHTTPRedirectDelegate(), delegateQueue: nil)
    }()

    func reloadNetworkAuthorizationCache() {
        let hashes = DeckUserDefaults.authorizedNetworkPluginHashes
        let legacy = Set(DeckUserDefaults.authorizedNetworkPlugins)
        networkAuthCacheLock.lock()
        authorizedNetworkPluginHashesCache = hashes
        authorizedNetworkLegacyPluginsCache = legacy
        networkAuthCacheLock.unlock()
    }

    func isNetworkAuthorized(pluginId: String, scriptHash: String?) -> Bool {
        guard let scriptHash = scriptHash?.trimmingCharacters(in: .whitespacesAndNewlines),
              !scriptHash.isEmpty else {
            return false
        }

        networkAuthCacheLock.lock()
        let storedHash = authorizedNetworkPluginHashesCache[pluginId]
        let hasLegacyAuth = authorizedNetworkLegacyPluginsCache.contains(pluginId)
        networkAuthCacheLock.unlock()

        if let storedHash {
            if storedHash == scriptHash {
                return true
            }

            // The user already authorized this plugin ID; renew the hash after a script update so edits do not lose network access.
            DeckUserDefaults.authorizeNetworkPlugin(pluginId: pluginId, scriptHash: scriptHash)
            networkAuthCacheLock.lock()
            authorizedNetworkPluginHashesCache[pluginId] = scriptHash
            networkAuthCacheLock.unlock()
            log.info("Rebound network authorization hash for plugin: \(pluginId)")
            return true
        }

        // Legacy behavior: a legacy grant is migrated to a hash binding.
        if hasLegacyAuth {
            DeckUserDefaults.authorizeNetworkPlugin(pluginId: pluginId, scriptHash: scriptHash)
            networkAuthCacheLock.lock()
            authorizedNetworkPluginHashesCache[pluginId] = scriptHash
            authorizedNetworkLegacyPluginsCache.remove(pluginId)
            networkAuthCacheLock.unlock()
            return true
        }

        return false
    }

    func setupNetworkAPI(context: JSContext, pluginId: String, executionState: ExecutionState) {
        // Synchronous fetch (JSContext has no native Promise), built on __deckFetch; supports interruption.
        let fetchSync: @convention(block) (String, JSValue?) -> JSValue = { urlString, options in
            let jsContext = JSContext.current() ?? context
            
            if executionState.isInterrupted() {
                return Self.createFetchError(context: jsContext, message: "Script interrupted")
            }

            guard let url = URL(string: urlString) else {
                log.error("[JS \(pluginId)] Invalid URL: \(urlString)")
                return Self.createFetchError(context: jsContext, message: "Invalid URL")
            }

            // Restrict to http/https to avoid unintentionally granting local file access via URLSession.
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                log.error("[JS \(pluginId)] Unsupported URL scheme: \(urlString)")
                return Self.createFetchError(context: jsContext, message: "Only http/https URLs are allowed")
            }

            if let rejection = DeckOutboundNetworkPolicy.rejectionReason(for: url) {
                log.error("[JS \(pluginId)] Blocked local/private URL: \(rejection)")
                return Self.createFetchError(
                    context: jsContext,
                    message: NSLocalizedString("不允许访问本机或内网地址", comment: "Script plugin fetch error: blocked private network")
                )
            }

            var request = URLRequest(url: url)
            let maxWaitTime = max(1, min(10, TimeInterval(DeckUserDefaults.scriptTimeout)))
            request.timeoutInterval = maxWaitTime

            if let opts = options, !opts.isUndefined, !opts.isNull {
                if let method = opts.forProperty("method")?.toString(), !method.isEmpty {
                    request.httpMethod = method.uppercased()
                }

                if let headers = opts.forProperty("headers"), !headers.isUndefined {
                    if let headerDict = headers.toDictionary() as? [String: String] {
                        for (key, value) in headerDict {
                            request.setValue(value, forHTTPHeaderField: key)
                        }
                    }
                }

                if let body = opts.forProperty("body"), !body.isUndefined, !body.isNull {
                    if let bodyString = body.toString() {
                        request.httpBody = bodyString.data(using: .utf8)
                    }
                }
            }

            let responseBox = PluginNetworkResponseBox()

            let semaphore = DispatchSemaphore(value: 0)

            let task = Self.pluginNetworkSession.dataTask(with: request) { data, response, error in
                responseBox.update(data: data, response: response, error: error)
                semaphore.signal()
            }
            task.resume()

            // Wait for the request, polling the interrupt state periodically
            let checkInterval: TimeInterval = 0.5
            let deadline = Date().addingTimeInterval(maxWaitTime)

            while true {
                let remaining = max(0, deadline.timeIntervalSinceNow)
                if remaining <= 0 {
                    break
                }
                let waitInterval = min(checkInterval, remaining)
                let result = semaphore.wait(timeout: .now() + waitInterval)

                if result == .success {
                    break
                }

                if executionState.isInterrupted() {
                    task.cancel()
                    log.info("[JS \(pluginId)] Fetch cancelled due to script interruption")
                    return Self.createFetchError(context: jsContext, message: "Request cancelled")
                }
            }

            if Date() >= deadline {
                task.cancel()
                log.error("[JS \(pluginId)] Fetch timeout: \(urlString)")
                return Self.createFetchError(context: jsContext, message: "Request timeout")
            }

            let responseSnapshot = responseBox.snapshot()

            if let error = responseSnapshot.error {
                log.error("[JS \(pluginId)] Fetch error: \(error.localizedDescription)")
                return Self.createFetchError(context: jsContext, message: error.localizedDescription)
            }

            if let data = responseSnapshot.data, data.count > Self.maxFetchResponseBytes {
                log.error("[JS \(pluginId)] Fetch response too large (\(data.count) bytes): \(urlString)")
                return Self.createFetchError(context: jsContext, message: "Response too large")
            }

            return Self.createFetchResponse(
                context: jsContext,
                data: responseSnapshot.data,
                status: responseSnapshot.response?.statusCode ?? 0,
                statusText: HTTPURLResponse.localizedString(forStatusCode: responseSnapshot.response?.statusCode ?? 0)
            )
        }

        context.setObject(fetchSync, forKeyedSubscript: "__deckFetchSync" as NSString)

        // Synchronous thenable fetch wrapper (avoids returning a native Promise)
        context.evaluateScript("""
            var fetch = function(url, options) {
                var response = __deckFetchSync(url, options);

                response.then = function(onFulfilled, onRejected) {
                    if (response && response.error) {
                        if (onRejected) { return onRejected(new Error(response.error)); }
                        throw new Error(response.error);
                    }
                    return onFulfilled ? onFulfilled(response) : response;
                };

                response.catch = function(onRejected) {
                    if (response && response.error) {
                        if (onRejected) { return onRejected(new Error(response.error)); }
                        throw new Error(response.error);
                    }
                    return response;
                };

                return response;
            };
        """)

        log.info("Network API enabled for plugin: \(pluginId)")
    }

    private static func createFetchError(context: JSContext, message: String) -> JSValue {
        guard let errorObj = JSValue(newObjectIn: context) else {
            return JSValue(nullIn: context)
        }
        errorObj.setValue(message, forProperty: "error")
        return errorObj
    }

    private static func createFetchResponse(context: JSContext, data: Data?, status: Int, statusText: String) -> JSValue {
        guard let response = JSValue(newObjectIn: context) else {
            return JSValue(nullIn: context)
        }
        response.setValue(status, forProperty: "status")
        response.setValue(statusText, forProperty: "statusText")
        response.setValue(status >= 200 && status < 300, forProperty: "ok")

        let textFunc: @convention(block) () -> String = {
            guard let data = data, let text = String(data: data, encoding: .utf8) else {
                return ""
            }
            return text
        }
        response.setValue(JSValue(object: textFunc, in: context), forProperty: "text")

        let jsonFunc: @convention(block) () -> JSValue = {
            guard let data = data else {
                return JSValue(nullIn: context)
            }
            do {
                let json = try JSONSerialization.jsonObject(with: data)
                return JSValue(object: json, in: context)
            } catch {
                return JSValue(nullIn: context)
            }
        }
        response.setValue(JSValue(object: jsonFunc, in: context), forProperty: "json")

        return response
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
