import Testing

@Suite("What the AI may do for another device")
struct AIPermissionModeRemoteTests {
    @Test("It asks whenever the Mac's setting asks, and always before something that cannot be taken back", arguments: AIPermissionMode.allCases)
    func stricter(mode: AIPermissionMode) {
        let remote = mode.forRemoteQuestions
        #expect(remote.asks(before: .destroys))
        #expect(!remote.asks(before: .reads))
        for risk in [AIToolRisk.reads, .changes, .destroys] where mode.asks(before: risk) {
            #expect(remote.asks(before: risk))
        }
    }

    @Test("A setting that is stricter stays")
    func setting() {
        #expect(AIPermissionMode.ask.forRemoteQuestions == .ask)
        #expect(AIPermissionMode.auto.forRemoteQuestions == .auto)
        #expect(AIPermissionMode.full.forRemoteQuestions == .auto)
    }
}
