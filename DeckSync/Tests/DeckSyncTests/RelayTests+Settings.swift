// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

extension RelayTests {
    @Test func aDeskCarriesTheModeAndTheEfforts() throws {
        let model = RelayModel(provider: "anthropic", model: "opus", name: "Claude Opus", providerName: "Anthropic")
        let desk = RelayDesk(
            models: [model], selected: model, chats: [], modes: RelayMode.allCases, mode: .auto, canChangeMode: true,
            efforts: [model.id: ["low", "medium", "high"]], effort: "high")
        let message = RelayMessage(from: "mac", to: "phone", body: .desk(desk))
        let read = try JSONDecoder().decode(RelayMessage.self, from: JSONEncoder().encode(message))
        #expect(read == message)
    }

    @Test func aDeskOfAnOlderMacSaysNothingOfModes() throws {
        let old = #"{"models":[],"chats":[]}"#
        let desk = try JSONDecoder().decode(RelayDesk.self, from: Data(old.utf8))
        #expect(desk.mode == nil && desk.modes == nil && desk.efforts == nil && desk.effort == nil)
    }

    @Test func thePhoneAsksForAModeAndAnEffort() throws {
        let model = RelayModel(provider: "openai", model: "gpt", name: "GPT", providerName: "OpenAI")
        let message = RelayMessage(from: "phone", to: "mac", body: .settings(RelaySettings(mode: .full, model: model, effort: "low")))
        let read = try JSONDecoder().decode(RelayMessage.self, from: JSONEncoder().encode(message))
        #expect(read == message)
    }
}
