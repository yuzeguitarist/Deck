import Foundation
import Testing

/// How much of a plan is used is read from what each provider reports, without running a model.
@Suite("AI plan usage")
struct AIPlanUsageTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Claude Code's usage answer gives each window, its share used and when it starts over")
    func claude() throws {
        let line = Data("""
        {"type":"control_response","response":{"subtype":"success","request_id":"deck-usage","response":{\
        "subscription_type":"max","rate_limits_available":true,"rate_limits":{\
        "five_hour":{"utilization":2,"utilization_precise":1.8,"resets_at":"2027-01-15T08:00:00.621739+00:00"},\
        "seven_day":{"utilization":28,"resets_at":"2027-01-20T23:59:59Z"},"seven_day_opus":null}}}}
        """.utf8)
        #expect(AIPlanUsageReader.isControlResponse(line))
        let usage = try #require(AIPlanUsageReader.claude(line, readAt: now))
        #expect(usage.plan == "max")
        #expect(usage.windows.map(\.span) == [.fiveHours, .weekly])
        #expect(abs(usage.windows[0].used - 0.018) < 0.0001)
        #expect(usage.windows[1].used == 0.28)
        #expect(usage.windows[0].resetsAt == ISO8601DateFormatter().date(from: "2027-01-15T08:00:00Z"))
    }

    @Test("Other lines of Claude Code's output are not the answer")
    func claudeOtherLines() {
        let line = Data(#"{"type":"system","subtype":"init"}"#.utf8)
        #expect(!AIPlanUsageReader.isControlResponse(line))
        #expect(AIPlanUsageReader.claude(line, readAt: now) == nil)
        let failed = Data(#"{"type":"control_response","response":{"subtype":"error","error":"not available"}}"#.utf8)
        #expect(AIPlanUsageReader.claude(failed, readAt: now) == nil)
    }

    @Test("The ChatGPT usage endpoint gives its windows by length, shortest first")
    func chatGPT() throws {
        let body = Data("""
        {"plan_type":"pro","rate_limit":{"allowed":true,"limit_reached":false,\
        "secondary_window":{"used_percent":14,"limit_window_seconds":604800,"reset_after_seconds":3600,"reset_at":1800003600},\
        "primary_window":{"used_percent":0,"limit_window_seconds":18000,"reset_after_seconds":60,"reset_at":1800000060}}}
        """.utf8)
        let usage = try #require(AIPlanUsageReader.chatGPT(body, readAt: now))
        #expect(usage.plan == "pro")
        #expect(usage.windows.map(\.span) == [.fiveHours, .weekly])
        #expect(usage.windows[1].used == 0.14)
        #expect(usage.windows[1].resetsAt == Date(timeIntervalSince1970: 1_800_003_600))
        #expect(AIPlanUsageReader.chatGPT(Data(#"{"plan_type":"free"}"#.utf8), readAt: now) == nil)
    }

    @Test("A month-long ChatGPT window is monthly")
    func chatGPTMonthly() throws {
        let body = Data(#"{"rate_limit":{"primary_window":{"used_percent":50,"limit_window_seconds":2592000,"reset_at":0}}}"#.utf8)
        let usage = try #require(AIPlanUsageReader.chatGPT(body, readAt: now))
        #expect(usage.windows == [AIPlanUsage.Window(span: .monthly, used: 0.5, resetsAt: nil)])
    }

    @Test("The Antigravity CLI's usage command gives the Gemini group's windows")
    func antigravity() throws {
        let text = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[
            {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.25,"reset_time":"2027-01-20T01:53:38Z"},
            {"id":"gemini-5h","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]},
          {"name":"Claude and GPT models","buckets":[
            {"id":"3p-weekly","window":"weekly","remaining_fraction":0}]}]}}}
        """
        let usage = try #require(AIPlanUsageReader.antigravity(text, readAt: now))
        #expect(usage.windows.map(\.span) == [.fiveHours, .weekly])
        #expect(usage.windows[0] == AIPlanUsage.Window(span: .fiveHours, used: 0, resetsAt: nil))
        #expect(usage.windows[1].used == 0.75)
        #expect(AIPlanUsageReader.antigravity(#"{"status":"FAILED"}"#, readAt: now) == nil)
    }

    @Test("A window past its reset time has started over, and the fullest window is the ring's")
    func windowsAtTime() {
        let usage = AIPlanUsage(
            windows: [
                AIPlanUsage.Window(span: .fiveHours, used: 0.9, resetsAt: now.addingTimeInterval(-60)),
                AIPlanUsage.Window(span: .weekly, used: 0.4, resetsAt: now.addingTimeInterval(86_400))
            ],
            plan: nil,
            readAt: now.addingTimeInterval(-3600)
        )
        #expect(usage.windows(at: now).map(\.used) == [0, 0.4])
        #expect(usage.fullest(at: now)?.span == .weekly)
        #expect(usage.fullest(at: now.addingTimeInterval(-120))?.span == .fiveHours)
    }
}
