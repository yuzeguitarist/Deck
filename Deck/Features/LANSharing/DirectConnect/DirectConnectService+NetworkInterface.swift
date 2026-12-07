// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network

extension DirectConnectService {
    func getPhysicalInterfaceAsync() async -> NWInterface? {
        let task: Task<NWInterface?, Never>
        if let existing = interfaceWarmupTask {
            task = existing
        } else {
            let newTask = Task { @MainActor [weak self] in
                guard let self else { return nil as NWInterface? }
                let interface = await self.findPhysicalInterfaceAsync()
                self.cachedPhysicalInterface = interface
                self.interfaceCacheTime = Date()
                self.interfaceRefreshTask = nil
                return interface
            }
            interfaceWarmupTask = newTask
            task = newTask
        }
        return await task.value
    }

    // MARK: - Network Interface

    /// Returns the cached physical interface (non-blocking).
    func getPhysicalInterface() -> NWInterface? {
        let now = Date()

        let cached = cachedPhysicalInterface
        if let cacheTime = interfaceCacheTime,
           now.timeIntervalSince(cacheTime) < interfaceCacheTimeout,
           cached != nil {
            return cached
        }

        // Cache expired: refresh in the background (deduplicated, avoids repeatedly creating NWPathMonitor / queues)
        if interfaceRefreshTask == nil {
            interfaceRefreshTask = Task { [weak self] in
                guard let self else { return }
                let interface = await self.findPhysicalInterfaceAsync()
                self.cachedPhysicalInterface = interface
                self.interfaceCacheTime = Date()
                self.interfaceRefreshTask = nil
            }
        }

        return cached
    }

    /// Asynchronously finds the physical network interface (excludes VPN tunnels).
    nonisolated private func findPhysicalInterfaceAsync() async -> NWInterface? {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "deck.network.monitor")

            // Thread-safe flag so the continuation is resumed only once
            final class ResumeGuard: @unchecked Sendable {
                private var _resumed = false
                private let lock = NSLock()

                func tryResume() -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    if _resumed { return false }
                    _resumed = true
                    return true
                }
            }
            let guard_ = ResumeGuard()

            monitor.pathUpdateHandler = { path in
                // Ensure resume happens only once
                guard guard_.tryResume() else { return }

                monitor.cancel()

                // Prefer Wi-Fi or wired interfaces that have an RFC1918 address.
                for interface in path.availableInterfaces where LANNetwork.hasPrivateIPv4Address(on: interface.name) {
                    switch interface.type {
                    case .wifi, .wiredEthernet:
                        continuation.resume(returning: interface)
                        return
                    default:
                        continue
                    }
                }

                // Otherwise pick any non-VPN interface with an RFC1918 address.
                if let first = path.availableInterfaces.first(where: { $0.type != .other && LANNetwork.hasPrivateIPv4Address(on: $0.name) }) {
                    continuation.resume(returning: first)
                    return
                }

                continuation.resume(returning: nil)
            }

            monitor.start(queue: queue)

            // Timeout guard
            queue.asyncAfter(deadline: .now() + 1.0) {
                // Ensure resume happens only once
                guard guard_.tryResume() else { return }
                monitor.cancel()
                continuation.resume(returning: nil)
            }
        }
    }
}
