// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension AIToolService {
    /// The tools a chat's model gets: those most questions need, and scripts, which can use all of them.
    /// With `names` exactly those.
    func toolDefinitions(named names: Set<String>? = nil, hasFolders: Bool = false) -> [AIToolDefinition] {
        if let names { return (allTools + [scriptDefinition(allowed: names)]).filter { names.contains($0.name) } }
        guard AIScriptRunner.isAvailable else { return allTools }
        let needed = hasFolders ? Self.oftenNeeded.union([Self.folderTool]) : Self.oftenNeeded
        return allTools.filter { needed.contains($0.name) } + [scriptDefinition(allowed: nil)]
    }

    /// How the tools a guide is about are called in a script.
    func toolHelp(forSkill skill: String) -> String? {
        let tools = [("plugin", pluginTools), ("rule", ruleTools + pluginTools.prefix(1))].first { skill.contains($0.0) }?.1
        return tools.map { "Call these with run_script; give long code as its input.\n\n" + $0.map(\.signature).joined(separator: "\n\n") }
    }

    /// What an AI action of a smart rule works with: the clip that set it off, and the web.
    func smartRuleToolDefinitions() -> [AIToolDefinition] {
        toolDefinitions(named: Self.smartRuleTools)
    }

    nonisolated static let smartRuleTools: Set<String> = [
        "search_clipboard", "read_clipboard", "write_clipboard", "update_clipboard", "delete_clipboard", "transform_text",
        "list_script_plugins", "read_script_plugin", "read_skill_detail", "run_script_transform", "web_search", "web_fetch"
    ]

    /// Tools that are offered directly. Every definition costs tokens in every request, so rarely used tools are
    /// available only in scripts.
    private static let oftenNeeded: Set<String> = [
        "search_clipboard", "read_clipboard", "write_clipboard", "update_clipboard", "delete_clipboard", "copy_to_pasteboard", "queue_clipboard",
        "clipboard_stats", "transform_text", "save_template", "list_smart_rules", "generate_smart_rule", "modify_smart_rule", "delete_smart_rule",
        "record_memory", "read_skill_detail", "web_search", "web_fetch"
    ]

    func definition(of name: String) -> AIToolDefinition? {
        Self.byName[name] ?? (name == Self.scriptTool ? scriptDefinition(allowed: nil) : nil)
    }

    private static let byName = Dictionary(AIToolService.shared.allTools.map { ($0.name, $0) }) { first, _ in first }

    private var allTools: [AIToolDefinition] {
        clipboardTools + textTools + pluginTools + ruleTools + memoryTools + webTools + [folderDefinition]
    }

    private var folderDefinition: AIToolDefinition {
        AIToolDefinition(
            name: Self.folderTool,
            description: """
                Look into the folders the person attached. The path of a folder lists what is in it, that of a file returns its text, also from PDF, \
                Word and pictures. With `find` it returns the lines that have a text, in all files below. Nothing can be changed.
                """,
            parameters: [
                "path": .text("A folder or file in an attached folder; empty for that folder itself"),
                "find": .text("A text, or a regular expression between slashes"),
                "files": .text("Only files with such names below the folder, e.g. *.swift, *.md"), "offset": .number("Where to go on in a long file")
            ])
    }

    /// The tools a script can call.
    func scriptTools(allowed: Set<String>?) -> [AIToolDefinition] {
        allTools.filter { allowed?.contains($0.name) ?? true }
    }

    private func scriptDefinition(allowed: Set<String>?) -> AIToolDefinition {
        let others = scriptTools(allowed: allowed).filter { !Self.oftenNeeded.contains($0.name) }.map(\.name)
        let onlyHere = others.isEmpty ? "" : " Only in scripts: \(others.joined(separator: ", ")). help(\"name\") returns how to call one."
        return AIToolDefinition(
            name: Self.scriptTool,
            description: """
                Run JavaScript that uses Deck's tools and hands you the finished result. For work on many clips or files, or where each step needs the \
                last one's result. What one or two calls answer, call directly. Every tool is an async function with its usual parameters; it returns an \
                object and throws when it fails. Run what is independent with Promise.all. What they return stays here: you get only what you `return`.
                const { items } = await tools.search_clipboard({ query: "invoice /app:Mail" });
                const found = items.filter(i => /EUR/.test(i.text)).map(i => `${i.time} ${i.text.match(/[\\d.,]+ EUR/)[0]}`).join("\\n");
                await tools.copy_to_pasteboard({ text: found });
                return found;
                An item is { item_id, type, app, time, title, tag, text }, here with its whole text. No network or files of its own.\(onlyHere)
                """,
            parameters: [
                "code": .text("The body of an async function"),
                "input": .text("A long text or code for the script, where it is `input`, so that it needs no quoting")
            ], required: ["code"])
    }

    private var clipboardTools: [AIToolDefinition] {
        let ids = AIToolParameter.list("The clips' item_id", of: "integer")
        return [
            AIToolDefinition(
                name: "search_clipboard",
                description: """
                    Search everything the person has copied, newest first. `query` takes words and filters side by side. \
                    Filters: /app:Safari, /type:url (text, richText, code, url, image, file, color; lan for what came over the local network), \
                    /date:today (yesterday, last 7 days, this month, 2026-12-01), /lang:swift, /len:>500. \
                    A minus excludes (/-app:Chrome), + joins values (/app:Safari+Notes), quotes hold names with spaces (/app:"Visual Studio Code"). \
                    Where, when and what kind go into filters, what it says into words. Without a query it lists the newest clips. \
                    Long texts are cut to a snippet with their `length`; read_clipboard returns them whole.
                    """,
                parameters: [
                    "query": .text("Words and filters, e.g. invoice /app:Mail /date:last 30 days"),
                    "mode": .text(
                        "auto (default) takes exact matches, then similar meaning. semantic finds by meaning, regex by pattern.",
                        oneOf: ["auto", "exact", "fuzzy", "regex", "mixed", "semantic"]),
                    "tag": .text("Only clips with this tag"),
                    "limit": .number("At most this many: 10 by default, up to 50; in a script all, up to 1000. `more` says that others match, too.")
                ]),
            AIToolDefinition(
                name: "read_clipboard",
                description: "Read clips whole: their text, the text found in a picture, or the paths of copied files. Very long ones come in parts; go on from next_offset.",
                parameters: ["item_ids": ids, "offset": .number("Where to go on in a long text")], required: ["item_ids"]),
            AIToolDefinition(
                name: "write_clipboard",
                description: "Save a text as a new clip in the history. With copy it is also on the clipboard, ready to paste.",
                parameters: [
                    "text": .text("The text"), "title": .text("A title for it"), "tag": .text("A tag for it; made if there is none of this name"),
                    "copy": .flag("Also put it on the clipboard")
                ], required: ["text"]),
            AIToolDefinition(
                name: "update_clipboard",
                description: "Give clips a tag or a title. A tag that does not exist yet is made; an empty one takes the tag off.",
                parameters: ["item_ids": ids, "tag": .text("The tag's name"), "title": .text("The title")], required: ["item_ids"]),
            AIToolDefinition(
                name: "delete_clipboard", description: "Delete clips for good. Several at once are asked about once.",
                parameters: ["item_ids": ids], required: ["item_ids"]),
            AIToolDefinition(
                name: "copy_to_pasteboard",
                description: "Put a clip or a text on the clipboard, so that the person can paste it right away.",
                parameters: [
                    "item_id": .number("The clip"), "text": .text("A text instead of a clip"), "plain": .flag("Without the clip's formatting")
                ]),
            AIToolDefinition(
                name: "queue_clipboard",
                description: "Line up clips or texts in Deck's paste queue, for the person to paste them one after another, as for filling in a form.",
                parameters: ["item_ids": ids, "texts": .list("Texts instead of clips, in the order they are pasted", of: "string")]),
            AIToolDefinition(name: "list_tags", description: "List the tags clips can have."),
            AIToolDefinition(
                name: "clipboard_stats", description: "Count what was copied: by type and by app.",
                parameters: ["days": .number("How many days back, 30 by default")])
        ]
    }

    private var textTools: [AIToolDefinition] {
        [
            AIToolDefinition(
                name: "transform_text",
                description: "Convert a text exactly, where doing it yourself risks mistakes: encodings, hashes, formatting JSON, sorting lines.",
                parameters: [
                    "operation": .text("What to do", oneOf: TransformType.allCases.map(\.stableCode)),
                    "text": .text("The text"), "item_id": .number("A clip instead of a text")
                ], required: ["operation"]),
            AIToolDefinition(
                name: "list_templates", description: "List the texts the person keeps for reuse, by library.",
                parameters: ["query": .text("Only templates with these words")]),
            AIToolDefinition(
                name: "save_template", description: "Keep a text for reuse in one of the person's template libraries.",
                parameters: [
                    "text": .text("The text"), "item_id": .number("A clip instead of a text"), "library": .text("The library's name; made if there is none of this name")
                ])
        ]
    }

    private var pluginTools: [AIToolDefinition] {
        let id = AIToolParameter.text("The plugin's plugin_id")
        return [
            AIToolDefinition(
                name: "list_script_plugins", description: "List the installed script plugins: small JavaScript programs that convert text.",
                parameters: ["query": .text("Only plugins with these words"), "limit": .number("At most this many, 30 by default")]),
            AIToolDefinition(
                name: "read_script_plugin", description: "Read a plugin's manifest and code. Needed before changing it.",
                parameters: ["plugin_id": id], required: ["plugin_id"]),
            AIToolDefinition(
                name: "run_script_transform", description: "Run a plugin on a text and get what it returns.",
                parameters: ["plugin_id": id, "input": .text("The text")], required: ["plugin_id", "input"]),
            AIToolDefinition(
                name: "generate_script_plugin",
                description: "Create a plugin. Read the skill script-plugin-writer first. It is checked before it is saved: when diagnostics come back, fix them and call again.",
                parameters: [
                    "plugin_id": .text("Its folder's name; made up if left out"), "plugin_name": .text("The name people see"),
                    "manifest_json": .text("The whole manifest.json"), "script_code": .text("The script; it defines transform(input)"),
                    "requires_network": .flag("Whether it uses the network"), "overwrite": .flag("Replace a plugin of the same id")
                ], required: ["manifest_json", "script_code"]),
            AIToolDefinition(
                name: "modify_script_plugin",
                description: "Change a plugin with an apply_patch patch. Read the plugin and the skill script-plugin-writer first. Checked like a new one.",
                parameters: ["plugin_id": id, "patch": .text("From *** Begin Patch to *** End Patch")], required: ["plugin_id", "patch"]),
            AIToolDefinition(name: "delete_script_plugin", description: "Delete a plugin for good.", parameters: ["plugin_id": id], required: ["plugin_id"])
        ]
    }

    private var ruleTools: [AIToolDefinition] {
        let id = AIToolParameter.text("The rule's rule_id or its name")
        let logic = AIToolParameter.text("Whether all conditions have to hold or any of them", oneOf: ["all", "any"])
        let conditions = AIToolParameter.list(
            """
            Each {type, …}: content_contains{text}, content_matches{text: a regular expression}, source_app{text: the app's name}, \
            content_type{content_type: text, url, code, image, file or color}, content_length{compare_op: > < =, length}, has_custom_title{}
            """,
            of: "object")
        let actions = AIToolParameter.list(
            """
            Each {type, …}: add_tag{value}, mark_sensitive{}, auto_delete{minutes}, transform{transform: an operation of transform_text}, \
            ignore{} does not save it, ai_prompt{prompt: what an AI does with the clip}, script_plugin{plugin_id}
            """,
            of: "object")
        return [
            AIToolDefinition(
                name: "list_smart_rules", description: "List the smart rules, what Deck does by itself with newly copied things, with their conditions and actions.",
                parameters: ["query": .text("Only rules with these words in their name")]),
            AIToolDefinition(name: "read_smart_rule", description: "Read a rule's conditions and actions.", parameters: ["rule_id": id], required: ["rule_id"]),
            AIToolDefinition(
                name: "generate_smart_rule",
                description: "Create a smart rule: what Deck does by itself with everything copied from now on that fits. Make the conditions as narrow as the wish.",
                parameters: [
                    "rule_name": .text("The name people see"), "is_enabled": .flag("On from the start, which is the default"),
                    "condition_logic": logic, "conditions": conditions, "actions": actions
                ], required: ["rule_name", "conditions", "actions"]),
            AIToolDefinition(
                name: "modify_smart_rule", description: "Change a rule. What is left out stays; conditions and actions are replaced as a whole.",
                parameters: [
                    "rule_id": id, "rule_name": .text("A new name"), "is_enabled": .flag("Turn it on or off"), "condition_logic": logic,
                    "conditions": .list("As in generate_smart_rule", of: "object"), "actions": .list("As in generate_smart_rule", of: "object")
                ], required: ["rule_id"]),
            AIToolDefinition(name: "delete_smart_rule", description: "Delete a rule for good.", parameters: ["rule_id": id], required: ["rule_id"])
        ]
    }

    private var memoryTools: [AIToolDefinition] {
        [
            AIToolDefinition(
                name: "record_memory",
                description: "Remember one lasting fact about the person for later chats, in at most 30 characters. At most once per message.",
                parameters: ["memory": .text("The fact"), "ttl_seconds": .number("How long it will matter")], required: ["memory"]),
            AIToolDefinition(
                name: "delete_memory", description: "Forget facts about the person.",
                parameters: ["memories": .list("Their exact texts", of: "string")], required: ["memories"]),
            AIToolDefinition(
                name: "save_session_context",
                description: "Keep a long note about ongoing work for later chats: where a migration stands, what a client wants. Only its title and source are shown later, the rest on request.",
                parameters: [
                    "title": .text("At most 30 words or characters"), "source": .text("What it belongs to, at most 150"), "body": .text("The note"),
                    "ttl_seconds": .number("How long it will matter")
                ], required: ["title", "source", "body"]),
            AIToolDefinition(
                name: "read_session_context", description: "Read a saved note whole.", parameters: ["context_id": .text("The note's id")], required: ["context_id"]),
            AIToolDefinition(
                name: "delete_session_context", description: "Delete saved notes.",
                parameters: ["context_ids": .list("Their ids", of: "string")], required: ["context_ids"]),
            AIToolDefinition(
                name: "read_skill_detail", description: "Read one of Deck's guides.",
                parameters: ["skill_id": .text("The skill's id")], required: ["skill_id"])
        ]
    }

    private var webTools: [AIToolDefinition] {
        [
            AIToolDefinition(
                name: "web_search", description: "Search the web, for what is recent or what you are not sure of. The results have the passages that fit.",
                parameters: ["query": .text("What to search for, specific, with the year if it is about something recent"), "num_results": .number("5 by default, 20 at most")],
                required: ["query"]),
            AIToolDefinition(
                name: "web_fetch", description: "Read a web page. A long one comes in parts; go on from next_offset.",
                parameters: ["url": .text("Its address"), "offset": .number("Where to go on")],
                required: ["url"])
        ]
    }
}
