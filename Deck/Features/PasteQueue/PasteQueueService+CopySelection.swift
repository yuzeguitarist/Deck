// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import ApplicationServices
import Carbon

extension PasteQueueService {
    private nonisolated struct SendableAXElement: @unchecked Sendable {
        let element: AXUIElement
    }

    private nonisolated enum AXCopyLookupOutcome: Sendable {
        case found(SendableAXElement)
        case noSelection
        case unavailable
    }

    private nonisolated static let axMessagingTimeoutSeconds: Float = 0.25
    private nonisolated static let axTotalBudgetSeconds: TimeInterval = 0.25
    private static let modifierReleaseStepMilliseconds = 15
    private static let modifierReleaseMaxSteps = 20
    private static let changeCountPollStepMilliseconds = 15
    private static let changeCountPollMaxSteps = 14

    /// Captures the current selection in `targetApp` into an active Paste Stack.
    ///
    /// Prefers locale-independent off-main AX `Edit ▸ Copy` (`Cmd+C` menu item, immune to held hotkey
    /// modifiers and compatible with Mimestream), skips fallback beep when AX reports `enabled == false`,
    /// verifies active session & frontmost target app on MainActor right before pressing, and falls back
    /// to modifier-safe synthetic `⌘C` only after extra modifiers are physically released.
    func copySelectionFromFrontmostApp(targetApp: NSRunningApplication) {
        #if DEBUG
        if MemOptIsolation.isActive { return }
        #endif
        guard AXIsProcessTrusted() else { return }

        let targetPID = targetApp.processIdentifier
        guard targetPID != ProcessInfo.processInfo.processIdentifier else { return }

        cancelCopySelectionTask()
        let generation = copyTriggerGeneration
        let baselineChangeCount = ClipboardService.shared.pasteboard.changeCount
        let cKeyCode = cachedCKeyCode

        copySelectionTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.copyTriggerGeneration == generation {
                    self.copySelectionTask = nil
                }
            }

            let lookup = await Self.findAXEditCopyMenuItemOffMain(pid: targetPID)
            guard let self,
                  !Task.isCancelled,
                  self.copyTriggerGeneration == generation,
                  self.isCollectingCopies,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else {
                return
            }

            var triggered = false
            switch lookup {
            case .noSelection:
                // Native app confirmed Edit ▸ Copy is disabled (nothing selected); stay in Ready state without beeping.
                return
            case .found(let boxedMenuItem):
                triggered = await Self.pressAXMenuItemOffMain(boxedMenuItem)
                guard !Task.isCancelled,
                      self.copyTriggerGeneration == generation,
                      self.isCollectingCopies else {
                    return
                }
            case .unavailable:
                triggered = false
            }

            if !triggered {
                let posted = await self.postModifierSafeFallbackCommandC(
                    targetPID: targetPID,
                    cKeyCode: cKeyCode,
                    generation: generation
                )
                guard posted else { return }
            }

            await self.waitForPasteboardChangeAndCapture(
                baselineChangeCount: baselineChangeCount,
                generation: generation
            )
        }
    }

    // MARK: - Off-Main Budgeted AX Menu Traversal

    private nonisolated static func findAXEditCopyMenuItemOffMain(pid: pid_t) async -> AXCopyLookupOutcome {
        let worker = Task.detached(priority: .userInitiated) { () -> AXCopyLookupOutcome in
            let deadline = ProcessInfo.processInfo.systemUptime + axTotalBudgetSeconds

            enum BudgetedAXResult<T> {
                case value(T)
                case absent
                case failed
                case exhausted
            }

            func remainingBudgetSeconds() -> TimeInterval {
                deadline - ProcessInfo.processInfo.systemUptime
            }

            func applyRemainingTimeout(to element: AXUIElement) -> Bool {
                guard !Task.isCancelled else { return false }
                let remaining = remainingBudgetSeconds()
                guard remaining > 0.01 else { return false }
                let clamped = Float(min(Double(axMessagingTimeoutSeconds), max(0.02, remaining)))
                AXUIElementSetMessagingTimeout(element, clamped)
                return true
            }

            func budgetedValue(_ element: AXUIElement, attribute: String) -> BudgetedAXResult<CFTypeRef> {
                guard applyRemainingTimeout(to: element) else { return .exhausted }
                switch axValue(element, attribute: attribute) {
                case .value(let raw?):
                    return .value(raw)
                case .value(nil):
                    return .failed
                case .absent:
                    return .absent
                case .failed:
                    return .failed
                }
            }

            func budgetedElement(_ element: AXUIElement, attribute: String) -> BudgetedAXResult<AXUIElement> {
                switch budgetedValue(element, attribute: attribute) {
                case .exhausted:
                    return .exhausted
                case .failed:
                    return .failed
                case .absent:
                    return .absent
                case .value(let raw):
                    guard CFGetTypeID(raw) == AXUIElementGetTypeID() else {
                        return .failed
                    }
                    return .value(unsafeDowncast(raw, to: AXUIElement.self))
                }
            }

            func budgetedElements(_ element: AXUIElement, attribute: String) -> BudgetedAXResult<[AXUIElement]> {
                switch budgetedValue(element, attribute: attribute) {
                case .exhausted:
                    return .exhausted
                case .failed:
                    return .failed
                case .absent:
                    return .absent
                case .value(let raw):
                    guard let elements = raw as? [AXUIElement] else { return .failed }
                    return .value(elements)
                }
            }

            func budgetedString(_ element: AXUIElement, attribute: String) -> BudgetedAXResult<String> {
                switch budgetedValue(element, attribute: attribute) {
                case .exhausted:
                    return .exhausted
                case .failed:
                    return .failed
                case .absent:
                    return .absent
                case .value(let raw):
                    guard let string = raw as? String else { return .failed }
                    return .value(string)
                }
            }

            func budgetedBool(_ element: AXUIElement, attribute: String) -> BudgetedAXResult<Bool> {
                switch budgetedValue(element, attribute: attribute) {
                case .exhausted:
                    return .exhausted
                case .failed:
                    return .failed
                case .absent:
                    return .absent
                case .value(let raw):
                    if let boolValue = raw as? Bool { return .value(boolValue) }
                    if let number = raw as? NSNumber { return .value(number.boolValue) }
                    return .failed
                }
            }

            func budgetedInt(_ element: AXUIElement, attribute: String) -> BudgetedAXResult<Int> {
                switch budgetedValue(element, attribute: attribute) {
                case .exhausted:
                    return .exhausted
                case .failed:
                    return .failed
                case .absent:
                    return .absent
                case .value(let raw):
                    guard let number = raw as? NSNumber else { return .failed }
                    return .value(number.intValue)
                }
            }

            let axApp = AXUIElementCreateApplication(pid)
            guard case .value(let menuBar) = budgetedElement(axApp, attribute: kAXMenuBarAttribute),
                  case .value(let topLevelItems) = budgetedElements(menuBar, attribute: kAXChildrenAttribute),
                  !topLevelItems.isEmpty else {
                return .unavailable
            }

            // Skip index 0 (Apple) and 1 (App); prioritize Edit (3), then File (2), then remaining menus.
            var orderedIndices: [Int] = []
            orderedIndices.reserveCapacity(topLevelItems.count)
            for preferred in [3, 2] where preferred < topLevelItems.count {
                orderedIndices.append(preferred)
            }
            if topLevelItems.count > 4 {
                orderedIndices.append(contentsOf: 4..<topLevelItems.count)
            }

            for index in orderedIndices {
                let menuBarItem = topLevelItems[index]
                let barItemChildren: [AXUIElement]
                switch budgetedElements(menuBarItem, attribute: kAXChildrenAttribute) {
                case .value(let children) where !children.isEmpty:
                    barItemChildren = children
                case .value, .absent, .failed:
                    continue
                case .exhausted:
                    return .unavailable
                }

                var resolvedMenu: AXUIElement?
                for child in barItemChildren {
                    switch budgetedString(child, attribute: kAXRoleAttribute) {
                    case .value(let role) where role == kAXMenuRole:
                        resolvedMenu = child
                    case .value, .absent, .failed:
                        break
                    case .exhausted:
                        return .unavailable
                    }
                    if resolvedMenu != nil { break }
                }
                guard let menu = resolvedMenu ?? barItemChildren.first else { continue }

                let menuItems: [AXUIElement]
                switch budgetedElements(menu, attribute: kAXChildrenAttribute) {
                case .value(let children):
                    menuItems = children
                case .absent, .failed:
                    continue
                case .exhausted:
                    return .unavailable
                }

                // Inspect depth-1 menu items only (never recurse into submenus such as History/Bookmarks/Fonts).
                for menuItem in menuItems {
                    let cmdChar: String
                    switch budgetedString(menuItem, attribute: kAXMenuItemCmdCharAttribute) {
                    case .value(let char):
                        cmdChar = char
                    case .absent, .failed:
                        // Skip unreadable non-candidate menu items so a later Copy item can still be found.
                        continue
                    case .exhausted:
                        return .unavailable
                    }
                    guard cmdChar.uppercased() == "C" else { continue }

                    switch budgetedValue(menuItem, attribute: kAXMenuItemCmdVirtualKeyAttribute) {
                    case .absent:
                        break
                    case .value:
                        continue
                    case .failed, .exhausted:
                        return .unavailable
                    }

                    // In macOS AX, absent or 0 (`kMenuNoModifiers`) means Command-only (Shift=1, Option=2, Control=4, NoCmd=8).
                    // Any AX read failure on a candidate must fail closed rather than looking like Command-only.
                    switch budgetedInt(menuItem, attribute: kAXMenuItemCmdModifiersAttribute) {
                    case .absent:
                        break
                    case .value(let modifiers) where modifiers == 0:
                        break
                    case .value:
                        continue
                    case .failed, .exhausted:
                        return .unavailable
                    }

                    guard case .value(let enabled) = budgetedBool(menuItem, attribute: kAXEnabledAttribute) else {
                        return .unavailable
                    }
                    guard enabled else {
                        return .noSelection
                    }
                    return .found(SendableAXElement(element: menuItem))
                }
            }

            return .unavailable
        }

        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private nonisolated static func pressAXMenuItemOffMain(_ boxedItem: SendableAXElement) async -> Bool {
        let worker = Task.detached(priority: .userInitiated) { () -> Bool in
            guard !Task.isCancelled else { return false }
            AXUIElementSetMessagingTimeout(boxedItem.element, axMessagingTimeoutSeconds)
            return AXUIElementPerformAction(boxedItem.element, kAXPressAction as CFString) == .success
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private nonisolated enum AXReadResult {
        case value(CFTypeRef?)
        case absent
        case failed
    }

    private nonisolated static func axValue(_ element: AXUIElement, attribute: String) -> AXReadResult {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        switch status {
        case .success:
            return .value(value)
        case .noValue, .attributeUnsupported:
            return .absent
        default:
            return .failed
        }
    }

    // MARK: - Modifier-Safe Fallback Synthetic ⌘C & Bounded Settlement Wait

    private func postModifierSafeFallbackCommandC(
        targetPID: pid_t,
        cKeyCode: UInt16,
        generation: UInt64
    ) async -> Bool {
        let extraModifiers: CGEventFlags = [.maskShift, .maskAlternate, .maskControl]
        for _ in 0..<Self.modifierReleaseMaxSteps {
            guard !Task.isCancelled,
                  copyTriggerGeneration == generation,
                  isCollectingCopies,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else {
                return false
            }
            let liveFlags = CGEventSource.flagsState(.combinedSessionState)
            if liveFlags.intersection(extraModifiers).isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(Self.modifierReleaseStepMilliseconds))
        }

        // Never post synthetic Cmd+C while Shift/Option/Control are still physically held (which can
        // trigger Shift+Cmd+C / Ctrl+Cmd+C in apps or terminals).
        guard !Task.isCancelled,
              copyTriggerGeneration == generation,
              isCollectingCopies,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID,
              CGEventSource.flagsState(.combinedSessionState).intersection(extraModifiers).isEmpty else {
            return false
        }

        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0.0
        guard let source,
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(cKeyCode), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(cKeyCode), keyDown: false) else {
            return false
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        DeckSyntheticKeyboardEvent.mark(keyDown)
        DeckSyntheticKeyboardEvent.mark(keyUp)

        keyDown.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(15))
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    private func waitForPasteboardChangeAndCapture(
        baselineChangeCount: Int,
        generation: UInt64
    ) async {
        for _ in 0..<Self.changeCountPollMaxSteps {
            guard !Task.isCancelled, copyTriggerGeneration == generation, isCollectingCopies else { return }
            if ClipboardService.shared.pasteboard.changeCount != baselineChangeCount {
                await ClipboardService.shared.checkForChanges()
                return
            }
            try? await Task.sleep(for: .milliseconds(Self.changeCountPollStepMilliseconds))
        }
    }
}
