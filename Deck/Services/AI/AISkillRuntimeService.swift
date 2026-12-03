// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Sync bundled skills into Application Support and build runtime skill context.

import Foundation

private struct AISkillIndexFile: Codable {
    let skills: [AISkillIndexEntry]
}

private struct AISkillIndexEntry: Codable {
    let id: String
    let name: String
    let description: String
    let tags: [String]?
    let riskLevel: String?
    let detailPath: String
    let version: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case tags
        case riskLevel = "risk_level"
        case detailPath = "detail_path"
        case version
    }
}

struct AISkillCatalogItem: Sendable {
    let id: String
    let name: String
    let description: String
    let detailPath: String
    let riskLevel: String
    let version: String
}

struct AISkillDetailPayload: Sendable {
    let skill: AISkillCatalogItem
    let content: String
    let truncated: Bool
}

final class AISkillRuntimeService {
    static let shared = AISkillRuntimeService()

    private let fileManager = FileManager.default
    private let maxDetailChars = 12_000
    private var hasAttemptedSync = false
    private var cachedIndex: [AISkillIndexEntry] = []

    private init() {}

    func runtimeSkillContext(for _: String) -> String {
        syncSkillsIfNeeded()
        let index = loadSkillIndex()
        guard !index.isEmpty else { return "" }

        var lines: [String] = []
        lines.append("<skills_runtime_context>")
        lines.append("skills_root: \(skillsRootURL.path)")
        lines.append("available_skills:")
        for item in index {
            lines.append("- id: \(item.id)")
            lines.append("  name: \(item.name)")
            lines.append("  description: \(item.description)")
            lines.append("  detail_path: \(item.detailPath)")
            let risk = item.riskLevel?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let risk, !risk.isEmpty {
                lines.append("  risk_level: \(risk)")
            }
            let version = item.version?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let version, !version.isEmpty {
                lines.append("  version: \(version)")
            }
        }
        lines.append("detail_loading: Call tool `read_skill_detail` with `skill_id` when full SKILL.md content is needed.")
        lines.append("</skills_runtime_context>")
        return lines.joined(separator: "\n")
    }

    func listSkillCatalog() -> [AISkillCatalogItem] {
        syncSkillsIfNeeded()
        return loadSkillIndex().map(Self.catalogItem(from:))
    }

    func readSkillDetail(skillID: String) -> AISkillDetailPayload? {
        let normalizedID = skillID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalizedID.isEmpty else { return nil }

        syncSkillsIfNeeded()
        let index = loadSkillIndex()
        guard let item = index.first(where: { $0.id.lowercased() == normalizedID }),
              let detail = loadSkillDetail(for: item) else {
            return nil
        }

        return AISkillDetailPayload(
            skill: Self.catalogItem(from: item),
            content: detail.content,
            truncated: detail.truncated
        )
    }

    private var skillsRootURL: URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Deck", isDirectory: true)
            .appendingPathComponent("AISkills", isDirectory: true)
    }

    private var indexURL: URL {
        skillsRootURL.appendingPathComponent("skills-index.json", isDirectory: false)
    }

    private var bundleSkillsSourceURL: URL? {
        if let bundleURL = Bundle.main.resourceURL?.appendingPathComponent("skills", isDirectory: true),
           fileManager.fileExists(atPath: bundleURL.path) {
            return bundleURL
        }

        if let bundleURL = Bundle.main.resourceURL?.appendingPathComponent("Resources/skills", isDirectory: true),
           fileManager.fileExists(atPath: bundleURL.path) {
            return bundleURL
        }

        let cwd = URL(fileURLWithPath: fileManager.currentDirectoryPath)
        let candidates = [
            cwd.appendingPathComponent("Deck/Deck/Deck/Resources/skills", isDirectory: true),
            cwd.appendingPathComponent("Deck/Deck/Resources/skills", isDirectory: true),
            cwd.appendingPathComponent("Deck/Resources/skills", isDirectory: true),
            cwd.appendingPathComponent("Resources/skills", isDirectory: true)
        ]
        for candidate in candidates where fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    private func syncSkillsIfNeeded() {
        if hasAttemptedSync { return }
        hasAttemptedSync = true

        guard let source = bundleSkillsSourceURL else {
            if syncSkillsFromFlatBundleIfPossible() {
                return
            }
            log.warn("AI Skills source folder not found in bundle/dev path.")
            return
        }

        do {
            let parent = skillsRootURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

            if fileManager.fileExists(atPath: skillsRootURL.path) {
                try fileManager.removeItem(at: skillsRootURL)
            }
            try fileManager.copyItem(at: source, to: skillsRootURL)
            log.info("AI Skills synced to Application Support: \(skillsRootURL.path)")
        } catch {
            log.error("Failed to sync AI Skills: \(error.localizedDescription)")
        }
    }

    private func loadSkillIndex() -> [AISkillIndexEntry] {
        if !cachedIndex.isEmpty {
            return cachedIndex
        }

        var data = try? Data(contentsOf: indexURL)
        if data == nil {
            data = bundledIndexData()
        }
        guard let finalData = data,
              let parsed = try? JSONDecoder().decode(AISkillIndexFile.self, from: finalData) else {
            log.warn("Failed to load skills index: \(indexURL.path)")
            return []
        }
        cachedIndex = parsed.skills
        return parsed.skills
    }

    private func loadSkillDetail(for item: AISkillIndexEntry) -> (content: String, truncated: Bool)? {
        let detailURL = skillsRootURL.appendingPathComponent(item.detailPath, isDirectory: false)
        let raw: String?
        if let fromLocal = try? String(contentsOf: detailURL, encoding: .utf8) {
            raw = fromLocal
        } else {
            raw = bundledSkillDetail(for: item)
        }

        guard let raw else {
            log.warn("Failed to read skill detail: \(detailURL.path)")
            return nil
        }
        if raw.count <= maxDetailChars {
            return (raw, false)
        }
        return (String(raw.prefix(maxDetailChars)) + "\n\n[truncated]", true)
    }

    private nonisolated static func catalogItem(from item: AISkillIndexEntry) -> AISkillCatalogItem {
        AISkillCatalogItem(
            id: item.id,
            name: item.name,
            description: item.description,
            detailPath: item.detailPath,
            riskLevel: normalizedNonEmpty(item.riskLevel) ?? "unknown",
            version: normalizedNonEmpty(item.version) ?? "unknown"
        )
    }

    private nonisolated static func normalizedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func bundledIndexData() -> Data? {
        guard let bundleRoot = Bundle.main.resourceURL else { return nil }
        let candidates = [
            bundleRoot.appendingPathComponent("skills/skills-index.json", isDirectory: false),
            bundleRoot.appendingPathComponent("Resources/skills/skills-index.json", isDirectory: false),
            bundleRoot.appendingPathComponent("skills-index.json", isDirectory: false)
        ]
        for url in candidates where fileManager.fileExists(atPath: url.path) {
            return try? Data(contentsOf: url)
        }
        return nil
    }

    private func bundledSkillDetail(for item: AISkillIndexEntry) -> String? {
        guard let bundleRoot = Bundle.main.resourceURL else { return nil }
        let detailName = URL(fileURLWithPath: item.detailPath).lastPathComponent
        let candidates = [
            bundleRoot.appendingPathComponent("skills/\(item.detailPath)", isDirectory: false),
            bundleRoot.appendingPathComponent("Resources/skills/\(item.detailPath)", isDirectory: false),
            bundleRoot.appendingPathComponent(item.detailPath, isDirectory: false),
            bundleRoot.appendingPathComponent(detailName, isDirectory: false)
        ]
        for url in candidates where fileManager.fileExists(atPath: url.path) {
            if let content = try? String(contentsOf: url, encoding: .utf8) {
                return content
            }
        }
        return nil
    }

    private func syncSkillsFromFlatBundleIfPossible() -> Bool {
        guard let bundleRoot = Bundle.main.resourceURL,
              let indexData = bundledIndexData(),
              let parsed = try? JSONDecoder().decode(AISkillIndexFile.self, from: indexData) else {
            return false
        }

        do {
            if fileManager.fileExists(atPath: skillsRootURL.path) {
                try fileManager.removeItem(at: skillsRootURL)
            }
            try fileManager.createDirectory(at: skillsRootURL, withIntermediateDirectories: true)

            try copyData(indexData, to: indexURL)

            for item in parsed.skills {
                try copySkillDetailAndAssetsFromBundle(item, bundleRoot: bundleRoot)
            }

            cachedIndex = parsed.skills
            log.info("AI Skills rebuilt from flat bundle resources: \(skillsRootURL.path)")
            return true
        } catch {
            log.error("Failed to rebuild AI Skills from flat bundle: \(error.localizedDescription)")
            return false
        }
    }

    private func copySkillDetailAndAssetsFromBundle(_ item: AISkillIndexEntry, bundleRoot: URL) throws {
        let detailDestination = skillsRootURL.appendingPathComponent(item.detailPath, isDirectory: false)
        let skillRelativeDir = (item.detailPath as NSString).deletingLastPathComponent
        let detailName = URL(fileURLWithPath: item.detailPath).lastPathComponent

        let detailCandidates = [
            bundleRoot.appendingPathComponent("skills/\(item.detailPath)", isDirectory: false),
            bundleRoot.appendingPathComponent("Resources/skills/\(item.detailPath)", isDirectory: false),
            bundleRoot.appendingPathComponent(item.detailPath, isDirectory: false),
            bundleRoot.appendingPathComponent(detailName, isDirectory: false)
        ]

        guard let detailSource = detailCandidates.first(where: { fileManager.fileExists(atPath: $0.path) }) else {
            log.warn("Missing skill detail in bundle: \(item.detailPath)")
            return
        }

        try copyFile(from: detailSource, to: detailDestination)

        guard let detailRaw = try? String(contentsOf: detailSource, encoding: .utf8) else {
            return
        }

        let skillBaseURL = detailDestination.deletingLastPathComponent()
        let referencedPaths = extractRelativeAssetPaths(from: detailRaw)
        for relativePath in referencedPaths {
            try copyReferencedAssetFromBundle(
                relativePath,
                skillRelativeDir: skillRelativeDir,
                skillBaseURL: skillBaseURL,
                bundleRoot: bundleRoot
            )
        }
    }

    private func copyReferencedAssetFromBundle(
        _ relativePath: String,
        skillRelativeDir: String,
        skillBaseURL: URL,
        bundleRoot: URL
    ) throws {
        let cleaned = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.contains("://"), !cleaned.hasPrefix("/") else { return }

        let fileName = URL(fileURLWithPath: cleaned).lastPathComponent
        let sourceCandidates = [
            bundleRoot.appendingPathComponent("skills/\(skillRelativeDir)/\(cleaned)", isDirectory: false),
            bundleRoot.appendingPathComponent("Resources/skills/\(skillRelativeDir)/\(cleaned)", isDirectory: false),
            bundleRoot.appendingPathComponent("\(skillRelativeDir)/\(cleaned)", isDirectory: false),
            bundleRoot.appendingPathComponent(cleaned, isDirectory: false),
            bundleRoot.appendingPathComponent(fileName, isDirectory: false)
        ]

        guard let source = sourceCandidates.first(where: { fileManager.fileExists(atPath: $0.path) }) else {
            return
        }

        let destination = skillBaseURL.appendingPathComponent(cleaned, isDirectory: false)
        try copyFile(from: source, to: destination)
    }

    private func extractRelativeAssetPaths(from markdown: String) -> [String] {
        let pattern = #"([A-Za-z0-9._-]+/[A-Za-z0-9._/\-]+\.[A-Za-z0-9._-]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }
        let range = NSRange(markdown.startIndex..<markdown.endIndex, in: markdown)
        let matches = regex.matches(in: markdown, range: range)
        var paths: [String] = []
        for match in matches {
            guard let matchedRange = Range(match.range(at: 1), in: markdown) else { continue }
            let value = String(markdown[matchedRange])
            if !paths.contains(value) {
                paths.append(value)
            }
        }
        return paths
    }

    private func copyData(_ data: Data, to destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try data.write(to: destination)
    }

    private func copyFile(from source: URL, to destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: source, to: destination)
    }
}
