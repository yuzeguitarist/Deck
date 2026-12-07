// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon
import Combine
import Foundation

final class HotKeyService: ObservableObject {
    static let shared = HotKeyService()

    @Published private(set) var shouldShowOrbit = false
    @Published private(set) var mouseLocation: CGPoint = .zero

    private enum TriggerSource {
        case longPress
        case customShortcut
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var longPressTimer: DispatchSourceTimer?
    private var isTriggerHeld = false
    private var otherKeyPressed = false
    private var activeTrigger: TriggerSource?
    private let timerQueue = DispatchQueue(label: "com.orbit.hotkey.timer")

    private init() {}

    func startListening() {
        guard eventTap == nil else { return }

        let eventMask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { (_, type, event, refcon) -> Unmanaged<CGEvent>? in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<HotKeyService>.fromOpaque(refcon).takeUnretainedValue()
                return service.handleEvent(type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            print("HotKeyService: Failed to create event tap")
            return
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)

        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        CGEvent.tapEnable(tap: tap, enable: true)
        print("HotKeyService: Started")
    }

    func stopListening() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        cancelTimer()
    }

    func notifyOrbitDismissed() {
        DispatchQueue.main.async {
            self.shouldShowOrbit = false
            self.activeTrigger = nil
        }
    }

    static func checkAccessibilityPermission() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .flagsChanged:
            handleFlagsChanged(event: event)
            return Unmanaged.passUnretained(event)
        case .keyDown:
            return handleKeyDown(event: event) ? nil : Unmanaged.passUnretained(event)
        default:
            break
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleFlagsChanged(event: CGEvent) {
        let flags = event.flags
        let triggerModifier = OrbitConfig.triggerModifier
        let triggerPressed = triggerModifier.isPressed(in: flags)
        let otherModifiers = triggerModifier.otherModifiersPressed(in: flags)

        if triggerPressed && !otherModifiers {
            if !isTriggerHeld {
                isTriggerHeld = true
                otherKeyPressed = false
                startTimer()
            }
        } else {
            if isTriggerHeld {
                isTriggerHeld = false
                cancelTimer()

                if shouldShowOrbit, activeTrigger == .longPress {
                    dismissOrbit(activateSelected: true)
                }
            }
            otherKeyPressed = false
        }
    }

    private func handleKeyDown(event: CGEvent) -> Bool {
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return false
        }
        if handleCustomShortcut(event: event) {
            return true
        }
        if isTriggerHeld && !shouldShowOrbit {
            otherKeyPressed = true
            cancelTimer()
        }
        return false
    }

    private func startTimer() {
        cancelTimer()

        let threshold = OrbitConfig.longPressThreshold / 1000.0

        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + threshold)
        timer.setEventHandler { [weak self] in
            self?.onLongPress()
        }
        timer.resume()
        longPressTimer = timer
    }

    private func cancelTimer() {
        longPressTimer?.cancel()
        longPressTimer = nil
    }

    private func onLongPress() {
        guard !otherKeyPressed && isTriggerHeld else { return }

        DispatchQueue.main.async {
            self.showOrbit(source: .longPress)
        }
    }

    private func handleCustomShortcut(event: CGEvent) -> Bool {
        guard let shortcut = OrbitConfig.customShortcut else { return false }
        guard let nsEvent = NSEvent(cgEvent: event) else { return false }

        let modifiers = nsEvent.modifierFlags.intersection(TriggerShortcut.allowedModifierFlags)
        guard nsEvent.keyCode == shortcut.keyCode, modifiers == shortcut.modifiers else {
            return false
        }

        cancelTimer()
        isTriggerHeld = false
        otherKeyPressed = true

        DispatchQueue.main.async {
            if self.shouldShowOrbit {
                self.dismissOrbit(activateSelected: false)
            } else {
                self.showOrbit(source: .customShortcut)
            }
        }
        return true
    }

    private func showOrbit(source: TriggerSource) {
        let location = NSEvent.mouseLocation
        mouseLocation = location
        shouldShowOrbit = true
        activeTrigger = source

        NotificationCenter.default.post(
            name: NSNotification.Name("OrbitShouldShow"),
            object: nil,
            userInfo: ["show": true, "location": location]
        )
    }

    private func dismissOrbit(activateSelected: Bool) {
        DispatchQueue.main.async {
            self.shouldShowOrbit = false
            self.activeTrigger = nil

            NotificationCenter.default.post(
                name: NSNotification.Name("OrbitShouldShow"),
                object: nil,
                userInfo: ["show": false, "activate": activateSelected]
            )
        }
    }
}
