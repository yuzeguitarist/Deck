// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated extension ScriptPluginService {
    func isURL(_ candidate: URL, within directory: URL) -> Bool {
        let base = directory.resolvingSymlinksInPath().standardizedFileURL
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        let basePath = base.path.hasSuffix("/") ? base.path : (base.path + "/")
        return resolved.path.hasPrefix(basePath)
    }

    private func createExampleScripts() {
        let wordCountCharsLabel = NSLocalizedString("字符数", comment: "Default script output label: character count")
        let wordCountCharsNoSpaceLabel = NSLocalizedString("字符数(不含空格)", comment: "Default script output label: character count without spaces")
        let wordCountWordsLabel = NSLocalizedString("单词数", comment: "Default script output label: word count")
        let wordCountLinesLabel = NSLocalizedString("行数", comment: "Default script output label: line count")

        createDefaultScript(
            directoryName: "word-count",
            manifest: ScriptManifest(
                name: NSLocalizedString("字数统计", comment: "Default script name: word count"),
                description: NSLocalizedString("统计文本的字符数、单词数和行数", comment: "Default script description: word count"),
                author: defaultPluginAuthor,
                version: "1.0.0",
                main: "index.js",
                icon: "number",
                permissions: nil
            ),
            script: """
            function transform(input) {
                const chars = input.length;
                const charsNoSpace = input.replace(/\\s/g, '').length;
                const words = input.trim().split(/\\s+/).filter(w => w.length > 0).length;
                const lines = input.split('\\n').length;

                return "\(wordCountCharsLabel): " + chars + "\\n" +
                       "\(wordCountCharsNoSpaceLabel): " + charsNoSpace + "\\n" +
                       "\(wordCountWordsLabel): " + words + "\\n" +
                       "\(wordCountLinesLabel): " + lines;
            }
            """
        )

        createDefaultScript(
            directoryName: "remove-emoji",
            manifest: ScriptManifest(
                name: NSLocalizedString("去除表情符号", comment: "Default script name: remove emoji"),
                description: NSLocalizedString("移除文本中的表情符号", comment: "Default script description: remove emoji"),
                author: defaultPluginAuthor,
                version: "1.0.0",
                main: "index.js",
                icon: "face.smiling",
                permissions: nil
            ),
            script: """
            function buildEmojiRegex() {
                try {
                    return new RegExp(
                        "[\\\\p{Extended_Pictographic}\\\\p{Emoji_Presentation}\\\\p{Emoji}\\\\uFE0F\\\\uFE0E\\\\u200D\\\\u{1F3FB}-\\\\u{1F3FF}]",
                        "gu"
                    );
                } catch (e) {
                    return /[\\u{1F300}-\\u{1FAFF}\\u{2600}-\\u{27BF}\\u{1F1E6}-\\u{1F1FF}\\u{1F3FB}-\\u{1F3FF}\\uFE0F\\uFE0E\\u200D]/gu;
                }
            }

            function transform(input) {
                if (!input) {
                    return "";
                }
                const emojiRegex = buildEmojiRegex();
                let output = input.replace(emojiRegex, "");
                output = output.replace(/[\\uFE0F\\uFE0E\\u200D]/g, "");
                return output;
            }
            """
        )

        createDefaultScript(
            directoryName: "strip-markdown",
            manifest: ScriptManifest(
                name: NSLocalizedString("去除 Markdown 格式", comment: "Default script name: strip markdown"),
                description: NSLocalizedString("删除 Markdown 语法，保留纯文本内容", comment: "Default script description: strip markdown"),
                author: defaultPluginAuthor,
                version: "1.0.0",
                main: "index.js",
                icon: "doc.plaintext",
                permissions: nil
            ),
            script: """
            function stripBracketLinks(text, opener, minLabel) {
                // Same result as text.replace(/!?\\[([^\\]]*)\\]\\([^\\)]+\\)/g, "$1"), but each
                // unclosed "[" no longer rescans the text up to the next "]".
                let out = "";
                let copied = 0;
                let from = 0;
                let start;
                while ((start = text.indexOf(opener, from)) >= 0) {
                    const labelStart = start + opener.length;
                    const close = text.indexOf("]", labelStart);
                    if (close < 0) {
                        break;
                    }
                    if (close - labelStart >= minLabel && text.charAt(close + 1) === "(") {
                        const end = text.indexOf(")", close + 2);
                        if (end < 0) {
                            break;
                        }
                        if (end > close + 2) {
                            out += text.slice(copied, start) + text.slice(labelStart, close);
                            copied = end + 1;
                            from = copied;
                            continue;
                        }
                    }
                    from = close;
                }
                return out + text.slice(copied);
            }

            function transform(input) {
                if (!input) {
                    return "";
                }

                // "^\\s*" also swallows the blank lines before a marker. Every line start inside
                // one whitespace run sees the same text after the run, so it is tried only where
                // the previous line is not blank, and where at most one line break is left before
                // the next non-space character (a match can stop just before the last break of
                // the run). Retrying every line start made the work quadratic.
                const lineStart = /^(?:(?<!^[^\\S\\n\\u2028\\u2029]*[\\n\\u2028\\u2029])|(?=[^\\S\\n\\u2028\\u2029]*(?:[\\n\\u2028\\u2029][^\\S\\n\\u2028\\u2029]*)?\\S))/;

                let text = input.replace(/\\r\\n?/g, "\\n");

                text = text.replace(/```([\\s\\S]*?)```/g, function(_, code) {
                    return code;
                });
                text = text.replace(/`([^`]+)`/g, "$1");

                text = stripBracketLinks(text, "![", 0);
                text = stripBracketLinks(text, "[", 1);
                const lastAngle = text.lastIndexOf(">") + 1;
                text = text.slice(0, lastAngle).replace(/<((?:https?:\\/\\/|mailto:)[^>]+)>/g, "$1") + text.slice(lastAngle);

                text = text.replace(/^\\s{0,3}#{1,6}\\s+/gm, "");
                text = text.replace(/^\\s{0,3}>\\s?/gm, "");
                text = text.replace(new RegExp(lineStart.source + /\\s*([-*+]|\\d+\\.)\\s+/.source, "gm"), "");
                text = text.replace(new RegExp(lineStart.source + /\\s*([-*_])(?:\\s*\\1){2,}\\s*$/.source, "gm"), "");

                text = text.replace(/~~(.*?)~~/g, "$1");
                text = text.replace(/(\\*\\*|__)(.*?)\\1/g, "$2");
                text = text.replace(/(\\*|_)(.*?)\\1/g, "$2");

                // Table separator rows. When a run of "-|" cells does not end the line, the
                // second alternative skips the whole run so later rows are not rescanned.
                const cells = /\\s*(?:\\|\\s*)?:?-+:?\\s*\\|(?:\\s*:?-+:?\\s*\\|)*/.source;
                text = text.replace(new RegExp(lineStart.source + "(?:(" + cells + /\\s*$/.source + ")|" + cells + ")", "gm"), function(match, separator) {
                    return separator === undefined ? match : "";
                });
                text = text.replace(/\\|/g, " ");

                text = text.replace(/[^\\n\\u2028\\u2029]+/g, function(line) {
                    const lastClose = line.lastIndexOf(">") + 1;
                    return line.slice(0, lastClose).replace(/<\\/?.*?>/g, "") + line.slice(lastClose);
                });
                text = text.replace(/\\\\([\\\\`*_{}\\[\\]()#+\\-.!])/g, "$1");

                return text;
            }
            """
        )

        createDefaultScript(
            directoryName: "remove-empty-lines",
            manifest: ScriptManifest(
                name: NSLocalizedString("去空行", comment: "Default script name: remove empty lines"),
                description: NSLocalizedString("删除空白行，仅保留有内容的行", comment: "Default script description: remove empty lines"),
                author: defaultPluginAuthor,
                version: "1.0.0",
                main: "index.js",
                icon: "line.3.horizontal.decrease",
                permissions: nil
            ),
            script: """
            function transform(input) {
                if (!input) {
                    return "";
                }
                return String(input)
                    .replace(/\\r\\n?/g, "\\n")
                    .split("\\n")
                    .filter(function(line) { return line.trim().length > 0; })
                    .join("\\n");
            }
            """
        )

        createDefaultScript(
            directoryName: "extract-urls",
            manifest: ScriptManifest(
                name: NSLocalizedString("提取 URL", comment: "Default script name: extract url"),
                description: NSLocalizedString("提取文本中的 URL（基于 Deck SmartText 逻辑）", comment: "Default script description: extract url"),
                author: defaultPluginAuthor,
                version: "1.0.0",
                main: "index.js",
                icon: "link",
                permissions: nil
            ),
            script: """
            function transform(input) {
                return Deck.detectURLs(String(input || ""));
            }
            """
        )

        createDefaultScript(
            directoryName: "extract-emails",
            manifest: ScriptManifest(
                name: NSLocalizedString("提取邮箱", comment: "Default script name: extract email"),
                description: NSLocalizedString("提取文本中的邮箱地址（基于 Deck SmartText 逻辑）", comment: "Default script description: extract email"),
                author: defaultPluginAuthor,
                version: "1.0.0",
                main: "index.js",
                icon: "envelope",
                permissions: nil
            ),
            script: """
            function transform(input) {
                return Deck.detectEmails(String(input || ""));
            }
            """
        )

        createDefaultScript(
            directoryName: "line-number",
            manifest: ScriptManifest(
                name: NSLocalizedString("行号前缀", comment: "Default script name: line number prefix"),
                description: NSLocalizedString("为每行添加行号前缀", comment: "Default script description: line number prefix"),
                author: defaultPluginAuthor,
                version: "1.0.0",
                main: "index.js",
                icon: "list.number",
                permissions: nil
            ),
            script: """
            function transform(input) {
                if (input === null || input === undefined) {
                    return "";
                }
                var lines = String(input).replace(/\\r\\n?/g, "\\n").split("\\n");
                return lines.map(function(line, index) {
                    return (index + 1) + ". " + line;
                }).join("\\n");
            }
            """
        )

        log.info("Created default scripts")
    }

    func migrateDefaultScripts() {
        removeLegacyDefaultScripts()
        createExampleScripts()
    }

    private func removeLegacyDefaultScripts() {
        let fm = FileManager.default
        for name in legacyDefaultPluginDirectoryNames {
            let directory = scriptsDirectoryURL.appendingPathComponent(name, isDirectory: true)
            guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey]),
                  values.isDirectory == true else { continue }
            guard shouldRemoveLegacyDefaultScript(at: directory) else { continue }
            do {
                try fm.removeItem(at: directory)
                log.info("Removed legacy default script: \(name)")
            } catch {
                log.warn("Failed to remove legacy default script \(name): \(error.localizedDescription)")
            }
        }
    }

    private func createDefaultScript(
        directoryName: String,
        manifest: ScriptManifest,
        script: String
    ) {
        let directory = scriptsDirectoryURL.appendingPathComponent(directoryName, isDirectory: true)
        guard shouldOverwriteDefaultScript(at: directory) else { return }
        createExampleScript(at: directory, manifest: manifest, script: script)
    }

    private func shouldOverwriteDefaultScript(at directory: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return true }
        guard let manifest = loadManifest(at: directory) else { return true }
        if manifest.author == defaultPluginAuthor {
            return true
        }
        log.info("Skipping default script overwrite for user plugin: \(directory.lastPathComponent)")
        return false
    }

    private func shouldRemoveLegacyDefaultScript(at directory: URL) -> Bool {
        guard let manifest = loadManifest(at: directory) else { return true }
        return manifest.author == defaultPluginAuthor
    }

    private func loadManifest(at directory: URL) -> ScriptManifest? {
        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL, options: [.mappedIfSafe]),
              let manifest = try? JSONDecoder().decode(ScriptManifest.self, from: data) else {
            return nil
        }
        return manifest
    }

    private func createExampleScript(at directory: URL, manifest: ScriptManifest, script: String) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)

            let manifestURL = directory.appendingPathComponent("manifest.json")
            let manifestData = try JSONEncoder().encode(manifest)
            try manifestData.write(to: manifestURL)

            let scriptURL = directory.appendingPathComponent(manifest.main)
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        } catch {
            log.error("Failed to create example script at \(directory): \(error)")
        }
    }
}
