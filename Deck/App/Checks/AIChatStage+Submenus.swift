// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension AIChatStage {
    func press(line: CGFloat, of menu: AIChatMenuLevel) {
        let inset = AIChatMetrics.shadowInset
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: inset + 60, y: inset + menu.frame.height - SettingsMenuMetrics.padding - SettingsMenuMetrics.rowHeight * (line + 0.5)),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: menu.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1
            )
            if let event { menu.window.sendEvent(event) }
        }
    }

    /// Resting on an entry opens what belongs to it, and crossing others on the way there does not close it.
    func submenus(_ visible: CGRect) async throws {
        try await openMenu(NSPoint(x: controller.content.composer.frame.maxX - 90, y: 28))
        guard let menu = AIChatMenu.last, menu.isOpen, let models = menu.levels.first, let entries = models.model?.entries,
              let effort = entries.firstIndex(where: { $0.submenu != nil }), let permissions = entries.lastIndex(where: { $0.submenu != nil }) else {
            throw AIChatWindowCheck.Failure(description: "the model button opens nothing")
        }
        var pointer = CGPoint(x: models.frame.midX, y: models.frame.minY + 45)
        menu.pointer = { pointer }
        models.model?.pointerEntered(effort)
        try await settle(300)
        guard menu.levels.count == 2 else { throw AIChatWindowCheck.Failure(description: "resting on an entry opens nothing") }
        let efforts = menu.levels[1]
        try expect(!efforts.frame.intersects(models.frame), "the submenu covers its menu")
        try expect(visible.contains(efforts.frame), "the submenu is at \(efforts.frame) on a screen of \(visible)")
        try await pictures("effort-menu")
        // Over to the middle of the submenu, across another entry.
        let goal = CGPoint(x: efforts.frame.midX, y: efforts.frame.midY)
        pointer = CGPoint(x: pointer.x + (goal.x - pointer.x) / 5, y: pointer.y + (goal.y - pointer.y) / 5)
        models.model?.pointerEntered(permissions)
        pointer = goal
        try await settle(400)
        try expect(
            menu.levels.count == 2 && menu.levels[1] === efforts,
            "the submenu at \(efforts.frame) closes while the pointer is on its way to it from the menu at \(models.frame), which leaves \(menu.levels.count) open"
        )
        // Slowly there, with a stop in between that is shorter than one that means the entry.
        pointer = CGPoint(x: models.frame.midX, y: models.frame.minY + 45)
        models.model?.pointerEntered(effort)
        try await settle(200)
        let start = pointer
        for step in 1...60 {
            pointer = CGPoint(x: start.x + (goal.x - start.x) * CGFloat(step) / 60, y: start.y + (goal.y - start.y) * CGFloat(step) / 60)
            if step == 8 { models.model?.pointerEntered(permissions) }
            try await settle(step == 20 ? 120 : 15)
        }
        try expect(menu.levels.count == 2 && menu.levels[1] === efforts, "the submenu closes while the pointer is slowly on its way to it")
        // Halfway there, a pointer that stops on another entry means that entry.
        pointer = start
        models.model?.pointerEntered(effort)
        try await settle(200)
        for step in 1...10 {
            pointer = CGPoint(x: start.x + CGFloat(step) * 4, y: start.y - CGFloat(step) * 2)
            if step == 6 { models.model?.pointerEntered(permissions) }
            try await settle(15)
        }
        try await settle(600)
        try expect(menu.levels.count == 2 && menu.levels[1] !== efforts, "stopping on another entry leaves the submenu of the first open")
        // Back to the first entry, as before.
        pointer = CGPoint(x: models.frame.midX - 60, y: models.frame.minY + 45)
        models.model?.pointerEntered(effort)
        try await settle(400)
        // Straight down, the entry below is meant.
        let again = menu.levels.last
        pointer = CGPoint(x: models.frame.midX, y: models.frame.minY + 45)
        models.model?.pointerEntered(effort)
        pointer.y -= 30
        models.model?.pointerEntered(permissions)
        try await settle(300)
        try expect(menu.levels.count == 2 && menu.levels[1] !== again, "resting on another entry leaves the submenu of the first open")
        try await pictures("permission-menu")
        press(line: 1, of: models)
        try await settle(400)
        try expect(AIAccountStore.shared.selection.model == "opus" && !menu.isOpen, "choosing a model chose \(AIAccountStore.shared.selection.model)")
        AIAccountStore.shared.select(AIModelChoice(provider: .claude, model: "opus", effort: "high"))
    }
}
#endif
