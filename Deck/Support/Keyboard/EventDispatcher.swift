// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

@MainActor
final class EventDispatcher {
    static let shared = EventDispatcher()
    private init() {}
    
    private var monitorToken: Any?
    private var activeMask: NSEvent.EventTypeMask = []
    
    struct Handler {
        let key: String
        let mask: NSEvent.EventTypeMask
        let priority: Int
        let handler: (NSEvent) -> NSEvent?
    }
    
    private var handlers: [Handler] = []
    
    // MARK: - Lifecycle
    
    func start(matching mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged]) {
        if monitorToken != nil {
            guard activeMask != mask else { return }
            stop()
        }

        activeMask = mask
        
        monitorToken = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self = self else { return event }
            return self.handle(event: event)
        }
        
        log.debug("EventDispatcher started")
    }
    
    func stop() {
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
            monitorToken = nil
            activeMask = []
            log.debug("EventDispatcher stopped")
        }
    }
    
    // MARK: - Handler Registration
    
    func registerHandler(
        matching mask: NSEvent.EventTypeMask,
        key: String,
        priority: Int = 0,
        handler: @escaping (NSEvent) -> NSEvent?
    ) {
        handlers.removeAll { $0.key == key }
        
        let h = Handler(key: key, mask: mask, priority: priority, handler: handler)
        handlers.append(h)
        handlers.sort { $0.priority > $1.priority }
        start(matching: combinedMask())
        
        log.debug("Registered handler '\(key)' with priority \(priority)")
    }
    
    func unregisterHandler(_ key: String) {
        if handlers.contains(where: { $0.key == key }) {
            handlers.removeAll { $0.key == key }
            if handlers.isEmpty {
                stop()
            } else {
                start(matching: combinedMask())
            }
            log.debug("Unregistered handler '\(key)'")
        }
    }

    private func combinedMask() -> NSEvent.EventTypeMask {
        handlers.reduce(into: NSEvent.EventTypeMask()) { partialResult, handler in
            partialResult.formUnion(handler.mask)
        }
    }
    
    // MARK: - Event Dispatching
    
    private func handle(event: NSEvent) -> NSEvent? {
        var currentEvent = event
        
        for h in handlers {
            let eventMask = NSEvent.EventTypeMask(rawValue: 1 << currentEvent.type.rawValue)
            guard h.mask.contains(eventMask) else { continue }
            
            if let next = h.handler(currentEvent) {
                currentEvent = next
            } else {
                return nil
            }
        }
        
        return currentEvent
    }
}
