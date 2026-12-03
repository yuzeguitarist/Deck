// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum DiagnosticsUploadTrigger: String, Codable, Sendable {
    case scheduled
    case manual
}

struct DiagnosticsLogFile: Codable, Sendable {
    let name: String
    let modifiedAt: String?
    let size: Int
    let truncated: Bool
    let content: String
}

struct DiagnosticsReport: Codable, Sendable {
    let schemaVersion: Int
    let createdAt: String
    let from: String
    let to: String
    let appVersion: String
    let appBuild: String
    let bundleId: String
    let osVersion: String
    let locale: String
    let timezone: String
    let deviceName: String
    let clientId: String
    let trigger: String
    let memorySamples: [DiagnosticsMemorySample]
    let logs: [DiagnosticsLogFile]
}

@MainActor
final class DiagnosticsUploadService {
    static let shared = DiagnosticsUploadService()

    private let endpoint = URL(string: "https://deck-diagnostics-ingest.deckclip.app/v1/report")!
    private let uploadTokenEnvKey = "DECK_DIAGNOSTICS_UPLOAD_TOKEN"
    private let uploadTokenInfoPlistKey = "DeckDiagnosticsUploadToken"
    private let schemaVersion = 1
    private let maxPayloadBytes = 5 * 1024 * 1024
    private let maxLogBytesPerFile = 64 * 1024
    private let maxLogFiles = 2

    private var dailyTimer: Timer?
    private var hasStarted = false
    private var isUploading = false

    private init() {}

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        if DeckUserDefaults.diagnosticsUploadEnabled {
            DiagnosticsMemorySampler.shared.start()
            scheduleDailyUpload()
        }
    }

    func setEnabled(_ enabled: Bool) {
        DeckUserDefaults.diagnosticsUploadEnabled = enabled

        if enabled {
            DiagnosticsMemorySampler.shared.start()
            scheduleDailyUpload()
        } else {
            DiagnosticsMemorySampler.shared.stop()
            dailyTimer?.invalidate()
            dailyTimer = nil
        }
    }

    func uploadNow(trigger: DiagnosticsUploadTrigger = .manual) {
        Task { @MainActor [weak self] in
            await self?.runUpload(trigger: trigger)
        }
    }

    private func scheduleDailyUpload() {
        dailyTimer?.invalidate()

        let now = Date()
        let next = nextLocalThreePM(from: now)
        let interval = max(5, next.timeIntervalSince(now))

        dailyTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { _ in
            Task { @MainActor in
                DiagnosticsUploadService.shared.uploadNow(trigger: .scheduled)
                DiagnosticsUploadService.shared.scheduleDailyUpload()
            }
        }
        dailyTimer?.tolerance = 60
    }

    private func nextLocalThreePM(from date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current

        var components = calendar.dateComponents([.year, .month, .day], from: date)
        components.hour = 15
        components.minute = 0
        components.second = 0

        let candidate = calendar.date(from: components) ?? date
        if candidate <= date {
            return calendar.date(byAdding: .day, value: 1, to: candidate)
                ?? date.addingTimeInterval(24 * 60 * 60)
        }
        return candidate
    }

    // MARK: - Upload

    private func runUpload(trigger: DiagnosticsUploadTrigger) async {
        guard DeckUserDefaults.diagnosticsUploadEnabled else { return }
        guard !isUploading else { return }
        isUploading = true
        defer { isUploading = false }
        guard let uploadToken = resolveUploadToken() else {
            await log.warn("Diagnostics upload skipped: missing upload token configuration")
            return
        }

        let to = Date()
        let from = Calendar.current.date(byAdding: .day, value: -1, to: to) ?? to.addingTimeInterval(-86400)
        let clientId = ensureClientId()

        let payload = DiagnosticsReportBuilder.buildReportData(
            from: from,
            to: to,
            trigger: trigger,
            clientId: clientId,
            maxLogBytesPerFile: maxLogBytesPerFile,
            maxLogFiles: maxLogFiles
        )

        guard var payload else {
            await log.warn("Diagnostics upload skipped: failed to build report payload")
            return
        }

        if payload.count > maxPayloadBytes {
            await log.warn("Diagnostics upload payload too large (\(payload.count) bytes), retrying without logs")
            if let minimalPayload = DiagnosticsReportBuilder.buildReportData(
                from: from,
                to: to,
                trigger: trigger,
                clientId: clientId,
                maxLogBytesPerFile: 0,
                maxLogFiles: 0
            ), minimalPayload.count <= maxPayloadBytes {
                payload = minimalPayload
            } else {
                await log.warn("Diagnostics upload skipped: payload still too large")
                return
            }
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.setValue("Bearer \(uploadToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(clientId, forHTTPHeaderField: "X-Client-Id")
        request.setValue(appVersionString(), forHTTPHeaderField: "X-App-Version")
        request.setValue(isoString(from), forHTTPHeaderField: "X-Report-From")
        request.setValue(isoString(to), forHTTPHeaderField: "X-Report-To")
        request.setValue(String(schemaVersion), forHTTPHeaderField: "X-Schema-Version")
        request.setValue("0", forHTTPHeaderField: "X-Encrypted")

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                await log.warn("Diagnostics upload failed: invalid response")
                return
            }

            if (200..<300).contains(httpResponse.statusCode) {
                DeckUserDefaults.diagnosticsLastUploadAt = to
                await log.info("Diagnostics upload succeeded")
            } else {
                await log.warn("Diagnostics upload failed: status \(httpResponse.statusCode)")
            }
        } catch {
            await log.warn("Diagnostics upload failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    private func ensureClientId() -> String {
        let existing = DeckUserDefaults.diagnosticsClientId
        if !existing.isEmpty {
            return existing
        }

        let newId = UUID().uuidString
        DeckUserDefaults.diagnosticsClientId = newId
        return newId
    }

    private func appVersionString() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        return "\(version)-\(build)"
    }

    private func resolveUploadToken() -> String? {
        let envToken = ProcessInfo.processInfo.environment[uploadTokenEnvKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let envToken, !envToken.isEmpty {
            return envToken
        }

        let infoToken = (Bundle.main.object(forInfoDictionaryKey: uploadTokenInfoPlistKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let infoToken, !infoToken.isEmpty {
            return infoToken
        }

        return nil
    }

    private func isoString(_ date: Date) -> String {
        // `Date.ISO8601Format()` avoids creating formatter instances and is thread-safe.
        date.ISO8601Format()
    }
}

private enum DiagnosticsReportBuilder {
    private static let maxReportLogCount = 2

    static func buildReportData(
        from: Date,
        to: Date,
        trigger: DiagnosticsUploadTrigger,
        clientId: String,
        maxLogBytesPerFile: Int,
        maxLogFiles: Int
    ) -> Data? {
        let memorySamples = DiagnosticsMemorySampler.shared.readSamples(from: from, to: to)
        let logs = collectLogs(from: from, to: to, maxLogBytesPerFile: maxLogBytesPerFile, maxLogFiles: maxLogFiles)
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"

        let report = DiagnosticsReport(
            schemaVersion: 1,
            createdAt: isoString(Date()),
            from: isoString(from),
            to: isoString(to),
            appVersion: appVersion,
            appBuild: appBuild,
            bundleId: Bundle.main.bundleIdentifier ?? "unknown",
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            locale: Locale.current.identifier,
            timezone: TimeZone.current.identifier,
            deviceName: Host.current().localizedName ?? "Mac",
            clientId: clientId,
            trigger: trigger.rawValue,
            memorySamples: memorySamples,
            logs: logs
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try? encoder.encode(report)
    }

    private static func collectLogs(
        from: Date,
        to: Date,
        maxLogBytesPerFile: Int,
        maxLogFiles: Int
    ) -> [DiagnosticsLogFile] {
        guard maxLogBytesPerFile > 0, maxLogFiles > 0 else { return [] }
        let allLogs = AppLogger.getAllLogFiles()
        guard !allLogs.isEmpty else { return [] }

        let calendar = Calendar.current
        let startDay = calendar.startOfDay(for: from)
        let endDay = calendar.startOfDay(for: to)

        let matching = allLogs.filter { url in
            guard let logDate = logFileDate(from: url) else { return false }
            return logDate >= startDay && logDate <= endDay
        }

        let selected = (matching.isEmpty ? allLogs : matching)
            .prefix(min(maxLogFiles, maxReportLogCount))

        return selected.compactMap { readLogFile($0, maxBytes: maxLogBytesPerFile) }
    }

    private static func logFileDate(from url: URL) -> Date? {
        let name = url.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("Deck-") else { return nil }
        let dateString = String(name.dropFirst("Deck-".count))

        // Format is stable: "yyyy-MM-dd" (generated by AppLogger.dayString()).
        // Parsing manually avoids constructing a DateFormatter per file (DateFormatter is also not thread-safe).
        let parts = dateString.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        var comps = DateComponents()
        comps.calendar = calendar
        comps.year = year
        comps.month = month
        comps.day = day
        return calendar.date(from: comps)
    }

    private static func readLogFile(_ url: URL, maxBytes: Int) -> DiagnosticsLogFile? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = attributes?[.size] as? Int ?? 0
        let modifiedAt = (attributes?[.modificationDate] as? Date).map { isoString($0) }

        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }

            let fileLength = try handle.seekToEnd()
            let readSize = min(UInt64(maxBytes), fileLength)
            if readSize > 0 {
                try handle.seek(toOffset: fileLength - readSize)
            } else {
                try handle.seek(toOffset: 0)
            }

            let data = try handle.readToEnd() ?? Data()
            let content = String(decoding: data, as: UTF8.self)
            let filteredLines = filterImportantLogLines(content)
            if filteredLines.isEmpty { return nil }

            let limitedLines = filteredLines.suffix(200)
            let filteredContent = limitedLines.joined(separator: "\n")
            let truncated = fileLength > UInt64(maxBytes) || filteredLines.count > limitedLines.count

            return DiagnosticsLogFile(
                name: url.lastPathComponent,
                modifiedAt: modifiedAt,
                size: fileSize,
                truncated: truncated,
                content: filteredContent
            )
        } catch {
            return nil
        }
    }

    private static func filterImportantLogLines(_ content: String) -> [String] {
        let lines = content.split(whereSeparator: \.isNewline)
        return lines.compactMap { line in
            // Avoid allocating `uppercased()` copies for every line.
            let hasLevel =
                line.range(of: "[WARNING]", options: .caseInsensitive) != nil ||
                line.range(of: "[ERROR]", options: .caseInsensitive) != nil
            let hasCrashHint =
                line.range(of: "CRASH", options: .caseInsensitive) != nil ||
                line.range(of: "FATAL", options: .caseInsensitive) != nil ||
                line.range(of: "EXCEPTION", options: .caseInsensitive) != nil

            return (hasLevel || hasCrashHint) ? String(line) : nil
        }
    }

    private static func isoString(_ date: Date) -> String {
        date.ISO8601Format()
    }
}
