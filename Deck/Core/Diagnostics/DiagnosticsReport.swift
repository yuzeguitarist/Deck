// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A report has no event timeline. Dimensions come from the program, never from items or error descriptions.
nonisolated struct DiagnosticsReport: Codable, Equatable, Sendable {
    static let version = 2

    struct Access: Codable, Equatable, Sendable {
        let accessibility: PastePermission
        let inputMonitoring: Bool
        let historyEncryption: Bool
    }

    struct Environment: Codable, Equatable, Sendable {
        enum Architecture: String, Codable { case arm64, x86_64 }

        let appVersion: String
        let appBuild: String
        let osVersion: String
        let architecture: Architecture
        var access: Access
    }

    enum Operation: String, Codable, CaseIterable {
        case startup, renewal, panelOpen, capture, historyWrite, pasteboardWrite, pasteTarget, pasteShortcut, queuePaste
        case searchExact, searchFuzzy, searchMixed, searchRegex, searchSemantic
        case textRecognition, plugin, aiReply, syncOpen, syncHistory, updateCheck
        case inputTap, historyKeyAccess, historyKeyMetadata, historyKeyOriginal, historyKeyLocal
        case historyKeyCreate, historyKeySave, historySchema, historyEncrypt, historyDecrypt, historyExportRead, historyRecovery
    }

    enum Outcome: String, Codable, CaseIterable {
        case success, empty, cancelled, marksUpdated
        case failed, keyUnavailable, prepareFailed, databaseFailed, missingContent, writeFailed
        case permissionDenied, targetChanged, clipboardChanged, workerFailed, timeout, networkFailed, invalidResponse
        case keychainInvalid, keychainMissing, keychainUnavailable, itemDecodeFailed, authenticationFailed
        case interactionNotAllowed, interactionRequired, missingEntitlement, duplicateItem, unsupported
        case retrySuppressed, unreadable
    }

    struct Metric: Codable, Equatable, Sendable {
        let operation: Operation
        let outcome: Outcome
        var bins: [Int] = []

        // Bin n includes durations up to 2^n ms. Round up before taking the integer log.
        mutating func add(_ elapsed: Duration) {
            let (seconds, attoseconds) = elapsed.components
            let milliseconds = seconds * 1000 + (attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
            let index = Int64.bitWidth - (max(1, milliseconds) - 1).leadingZeroBitCount
            if index >= bins.count {
                bins.append(contentsOf: repeatElement(0, count: index + 1 - bins.count))
            }
            bins[index] += 1
        }
    }

    struct Issue: Codable, Equatable, Sendable {
        enum Level: String, Codable { case warning = "WARNING", error = "ERROR" }
        let level: Level
        let source: String
        let line: UInt
        let code: Int?
        var count = 1
    }

    struct Resources: Codable, Equatable, Sendable {
        var sessions = 0
        var interruptedRuns = 0
        var samples = 0
        var peakFootprintMiB: UInt64 = 0
        var cpuMilliseconds: UInt64 = 0
        var awakeMilliseconds: UInt64 = 0
        var diskReadKiB: UInt64 = 0
        var diskWriteKiB: UInt64 = 0
        var wakeups: UInt64 = 0
        var pressureWarnings = 0
        var pressureCritical = 0
    }

    private(set) var schemaVersion = version
    private(set) var reportId = UUID()
    let clientId: UUID
    let day: String
    let environment: Environment
    var resources = Resources()
    private(set) var metrics: [Metric] = []
    private(set) var issues: [Issue] = []

    mutating func record(_ operation: Operation, _ outcome: Outcome, elapsed: Duration) {
        if let index = metrics.firstIndex(where: { $0.operation == operation && $0.outcome == outcome }) {
            metrics[index].add(elapsed)
        } else {
            var metric = Metric(operation: operation, outcome: outcome)
            metric.add(elapsed)
            metrics.append(metric)
        }
    }

    mutating func record(_ issue: Issue) {
        if let index = issues.firstIndex(where: {
            $0.level == issue.level && $0.source == issue.source && $0.line == issue.line && $0.code == issue.code
        }) {
            issues[index].count += 1
        } else {
            issues.append(issue)
        }
    }
}
