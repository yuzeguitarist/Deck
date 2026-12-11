// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIToolService {
    /// Whether the tool may go on: the permission mode lets it, the person allowed it for this chat
    /// before, or says yes now. Without anyone to ask, the answer is no.
    /// `scope` limits an approval for the chat, for example to one host.
    func mayRun(_ call: AIToolCall, risk: AIToolRisk, scope: String? = nil) async -> Bool {
        guard !Task.isCancelled else { return false }
        let context = currentExecutionContext
        guard (context?.permissions ?? .ask).asks(before: risk) else { return true }
        let remembers = risk != .destroys || context?.asksEveryTime != true
        let permissionKey = call.tool + (scope ?? "")
        if remembers, let chat = context?.conversationID {
            let alreadyAllowed = stateLock.withLock { toolsAllowedInChat[chat]?.contains(permissionKey) == true }
            if alreadyAllowed { return true }
        }
        var handler = context?.approvalHandler
        #if DEBUG
        if context == nil { handler = approvalHandler }
        #endif
        guard let handler else { return false }
        let answer = await handler(call, risk)
        guard answer != .deny, !Task.isCancelled else { return false }
        if answer == .allowForChat, remembers, let chat = context?.conversationID {
            stateLock.withLock {
                _ = toolsAllowedInChat[chat, default: []].insert(permissionKey)
            }
        }
        return true
    }

    func risk(of rule: SmartRule) -> AIToolRisk {
        let preview = smartRuleService.makeApprovalPreview(for: rule)
        if preview.containsAIAutomation || preview.containsNetworkPlugin { return .destroys }
        let losesClips = rule.actions.contains { action in
            switch action {
            case .autoDelete, .ignore: return true
            case .addTag, .markSensitive, .transform, .aiPrompt: return false
            }
        }
        return losesClips ? .destroys : .changes
    }
}
