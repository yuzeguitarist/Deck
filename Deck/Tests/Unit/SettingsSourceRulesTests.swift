import Foundation
import Testing

/// Rules the settings sources keep. Pages pick values and offer actions through the settings menu:
/// system pickers and menus look different from it and can open outside the settings window.
/// Settings search lists only rows and sections that are on their page.
@Suite("Settings source rules")
struct SettingsSourceRulesTests {
    private static let settingsFolder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Views/Settings", isDirectory: true)

    private static let banned: [(pattern: String, name: String)] = [
        (#"\bPicker\s*\("#, "Picker"),
        (#"\bMenu\s*[({]"#, "Menu"),
        (#"\.contextMenu\b"#, "contextMenu"),
        (#"\.pickerStyle\s*\("#, "pickerStyle"),
        (#"\.menuStyle\s*\("#, "menuStyle"),
        (#"\bNSMenu(Item)?\b"#, "NSMenu"),
        (#"\bNSPopUpButton\b"#, "NSPopUpButton"),
        (#"\bNSPopover\b"#, "NSPopover")
    ]

    /// The files of each sidebar page, by `SettingsTab` raw value.
    private static let pageFiles: [String: [String]] = [
        "general": ["SettingsView.swift"],
        "keyboard": ["KeyboardSettingsView.swift"],
        "privacy": ["PrivacySettingsView.swift", "SecuritySettingsView.swift"],
        "storage": ["StorageSettingsView.swift", "StorageSettingsView+Maintenance.swift"],
        "about": ["AboutSettingsView.swift"],
        "aiAssistant": ["AISettingsView.swift"],
        "smartRules": ["SmartRulesView.swift"],
        "templateLibrary": ["TemplateLibrarySettingsView.swift"],
        "cursorAssistant": ["CursorAssistantSettingsView.swift", "CursorAssistantCustomShortcutRecorderView.swift"],
        "contextAware": ["ContextAwareSettingsView.swift"],
        "scriptPlugins": ["ScriptPluginsSettingsView.swift"],
        "cliBridge": ["CLIBridgeSettingsView.swift"],
        "orbit": ["OrbitSettingsView.swift"],
        "lanSharing": ["LANSharingSettingsView.swift"],
        "iosSync": ["IOSSyncSettingsView.swift"]
    ]

    private static func source(_ name: String) throws -> String {
        try String(contentsOf: settingsFolder.appendingPathComponent(name), encoding: .utf8)
    }

    @Test("Every settings search entry names a row or section on its page")
    func searchEntriesExist() throws {
        let index = try Self.source("SettingsSearchIndex.swift")
        let entry = try NSRegularExpression(
            pattern: #"\.init\(\.(\w+),\s*(?:NSLocalizedString\(|String\(localized:\s*)"((?:\\.|[^"\\])*)""#
        )
        let matches = entry.matches(in: index, range: NSRange(index.startIndex..., in: index))
        #expect(matches.count > 50)

        var findings: [String] = []
        for match in matches {
            guard let tabRange = Range(match.range(at: 1), in: index),
                  let titleRange = Range(match.range(at: 2), in: index) else { continue }
            let tab = String(index[tabRange])
            let title = String(index[titleRange])
            guard let files = Self.pageFiles[tab] else {
                findings.append("no page files for tab \(tab)")
                continue
            }
            let page = try files.map(Self.source).joined(separator: "\n")
            if !page.contains("\"" + title + "\"") {
                findings.append("\(tab): \(title)")
            }
        }
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
    }

    @Test("No settings page uses a system picker or menu")
    func noSystemMenus() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.settingsFolder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count > 10, "settings sources not found at \(Self.settingsFolder.path)")

        var findings: [String] = []
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in source.components(separatedBy: .newlines).enumerated() {
                let code = line.components(separatedBy: "//").first ?? line
                for rule in Self.banned where code.range(of: rule.pattern, options: .regularExpression) != nil {
                    findings.append("\(file.lastPathComponent):\(number + 1) uses \(rule.name)")
                }
            }
        }
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
    }
}
