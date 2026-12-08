// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

enum MonitoringAction: String, AppEnum {
    case pause = "pause"
    case resume = "resume"
    case pauseFor = "pauseFor"

    nonisolated static let typeDisplayRepresentation: TypeDisplayRepresentation = "监控操作"

    nonisolated static let caseDisplayRepresentations: [MonitoringAction: DisplayRepresentation] = [
        .pause: "暂停",
        .resume: "恢复",
        .pauseFor: "定时暂停"
    ]
}

struct ToggleClipboardMonitoring: AppIntent {
    nonisolated static let title: LocalizedStringResource = "控制剪贴板监控"
    nonisolated static let description = IntentDescription("暂停或恢复剪贴板记录")

    @Parameter(title: "操作", default: .pause)
    var action: MonitoringAction

    @Parameter(title: "暂停时长（分钟）")
    var duration: Int?

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("\(\.$action) 剪贴板记录")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        switch action {
        case .pause:
            await MainActor.run {
                ClipboardService.shared.pauseRecording()
            }
            return .result(value: String(localized: "已暂停剪贴板记录。"))

        case .resume:
            await MainActor.run {
                ClipboardService.shared.resumeRecording()
            }
            return .result(value: String(localized: "已恢复剪贴板记录。"))

        case .pauseFor:
            let mins = duration ?? 5
            await MainActor.run {
                ClipboardService.shared.pauseRecording(for: TimeInterval(mins * 60))
            }
            return .result(value: String(localized: "已暂停剪贴板记录 \(mins) 分钟。"))
        }
    }
}
