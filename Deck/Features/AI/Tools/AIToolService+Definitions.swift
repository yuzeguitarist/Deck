// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension AIToolService {
    func defaultToolDefinitions() -> [AIToolDefinition] {
        [
            AIToolDefinition(
                name: "search_clipboard",
                description: "Search Deck clipboard history. Supports auto/exact/fuzzy/regex/mixed/semantic modes, slash-rule queries, and structured filters.",
                parameters: [
                    "query": .init(type: "string", description: "Optional search keywords (may mix /app:, /type:, and other slash rules)"),
                    "mode": .init(type: "string", description: "Search mode", enumValues: ["auto", "exact", "fuzzy", "regex", "mixed", "semantic"], defaultValue: .string("auto")),
                    "limit": .init(type: "integer", description: "Max items to return (default 10, max 50)", defaultValue: .number(10)),
                    "type_filter": .init(
                        type: "array",
                        description: "Optional type filter (text/richText/code/url/file/image/color)",
                        items: .init(type: "string", enumValues: ["text", "richText", "code", "url", "file", "image", "color"])
                    ),
                    "tag_id": .init(type: "integer", description: "Optional tag ID"),
                    "rule_query": .init(type: "string", description: "Optional slash-rule string (e.g. /app:wechat /type:text /type:lan)"),
                    "rule_filters": .init(type: "object", description: "Optional structured rules (app/date/type/lang/len and exclude variants)")
                ],
                required: []
            ),
            AIToolDefinition(
                name: "write_clipboard",
                description: "Append a new text entry to Deck clipboard history. Requires user approval.",
                parameters: [
                    "text": .init(type: "string", description: "Text content to write")
                ],
                required: ["text"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "delete_clipboard",
                description: "Delete a text/link/code/color clipboard record. Requires user approval.",
                parameters: [
                    "item_id": .init(type: "integer", description: "ID of the record to delete")
                ],
                required: ["item_id"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "list_script_plugins",
                description: "List installed script plugins (manifest metadata only). Optional keyword search over plugin_id, plugin_name, and description.",
                parameters: [
                    "query": .init(type: "string", description: "Optional keyword (matches plugin_id / plugin_name / description)"),
                    "limit": .init(type: "integer", description: "Max items to return (optional, default 30, max 100)", defaultValue: .number(30))
                ],
                required: []
            ),
            AIToolDefinition(
                name: "read_script_plugin",
                description: "Load full plugin content by plugin_id (manifest + primary files) for incremental edits.",
                parameters: [
                    "plugin_id": .init(type: "string", description: "Target plugin ID (directory name)")
                ],
                required: ["plugin_id"]
            ),
            AIToolDefinition(
                name: "read_skill_detail",
                description: "Read one skill detail (SKILL.md) by skill_id on demand.",
                parameters: [
                    "skill_id": .init(type: "string", description: "Target skill ID from skills-index.json")
                ],
                required: ["skill_id"]
            ),
            AIToolDefinition(
                name: "record_memory",
                description: "Persist one long-term user memory for future turns. Constraints: <=30 chars, max one write per user turn.",
                parameters: [
                    "memory": .init(type: "string", description: "Memory text to persist. Must be short and reusable."),
                    "ttl_seconds": .init(type: "integer", description: "Expiry in seconds, selected by the AI based on expected relevance window.")
                ],
                required: ["memory"]
            ),
            AIToolDefinition(
                name: "delete_memory",
                description: "Delete saved long-term memories. No user approval required. Supports batch delete with no count limit.",
                parameters: [
                    "memory_id": .init(type: "string", description: "Single memory UUID to delete (optional)."),
                    "memory_ids": .init(type: "array", description: "Multiple memory UUIDs to delete (optional, unlimited).", items: .init(type: "string")),
                    "memory": .init(type: "string", description: "Single memory text to delete by exact content match (optional)."),
                    "memories": .init(type: "array", description: "Multiple memory texts to delete by exact content match (optional, unlimited).", items: .init(type: "string"))
                ],
                required: []
            ),
            AIToolDefinition(
                name: "save_session_context",
                description: "Save one encrypted long-form session/project context note (Skills-style YAML header + plain body). One file per save. Title/source caps: if text contains CJK Han use character count; otherwise English word count (title ≤30, source ≤150). No user approval. Max one save per user turn.",
                parameters: [
                    "title": .init(type: "string", description: "Short title for index injection."),
                    "source": .init(type: "string", description: "Provenance or scope (e.g. client, migration name)."),
                    "body": .init(type: "string", description: "Long plain-text body (not injected each turn)."),
                    "ttl_seconds": .init(type: "integer", description: "Optional expiry; AI picks based on expected relevance window.")
                ],
                required: ["title", "source", "body"]
            ),
            AIToolDefinition(
                name: "read_session_context",
                description: "Load full body of one saved session context by context_id (from injected session_context_index). Read-only; no user approval.",
                parameters: [
                    "context_id": .init(type: "string", description: "UUID from session_context_index")
                ],
                required: ["context_id"]
            ),
            AIToolDefinition(
                name: "delete_session_context",
                description: "Delete one or more saved session context notes by context_id. No user approval.",
                parameters: [
                    "context_id": .init(type: "string", description: "Single context UUID to delete (optional)."),
                    "context_ids": .init(type: "array", description: "Multiple context UUIDs (optional).", items: .init(type: "string"))
                ],
                required: []
            ),
            AIToolDefinition(
                name: "run_script_transform",
                description: "Run a script plugin to transform text. If the plugin declares network access and is not authorized, the user is prompted first; otherwise it runs immediately.",
                parameters: [
                    "plugin_id": .init(type: "string", description: "Target plugin ID (directory name)"),
                    "input": .init(type: "string", description: "Input text passed to transform(input)")
                ],
                required: ["plugin_id", "input"]
            ),
            AIToolDefinition(
                name: "generate_script_plugin",
                description: "Create a JavaScript script plugin from model output and save it under Deck's scripts directory. Native JSON/JavaScript preflight runs automatically before approval. Requires user approval.",
                parameters: [
                    "plugin_id": .init(type: "string", description: "Plugin directory ID (optional; auto-generated if omitted)"),
                    "plugin_name": .init(type: "string", description: "Display name (optional)"),
                    "manifest_json": .init(type: "string", description: "Full manifest.json content"),
                    "script_code": .init(type: "string", description: "Main script; must define transform(input)"),
                    "requires_network": .init(type: "boolean", description: "Declare network permission (optional, default false)", defaultValue: .bool(false)),
                    "overwrite": .init(type: "boolean", description: "Overwrite if the plugin already exists (optional, default false)", defaultValue: .bool(false))
                ],
                required: ["manifest_json", "script_code"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "modify_script_plugin",
                description: "Apply an apply_patch-style diff to an existing JavaScript plugin. The patch is preflighted in a temporary copy before approval. Requires user approval.",
                parameters: [
                    "plugin_id": .init(type: "string", description: "Target plugin ID (directory name)"),
                    "patch": .init(type: "string", description: "apply_patch-style patch; must include Begin/End Patch markers")
                ],
                required: ["plugin_id", "patch"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "delete_script_plugin",
                description: "Delete an existing JavaScript plugin directory by plugin_id. Requires user approval.",
                parameters: [
                    "plugin_id": .init(type: "string", description: "Target plugin ID (directory name)")
                ],
                required: ["plugin_id"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "generate_smart_rule",
                description: "Create a new Deck Smart Rule from structured conditions and actions. The rule is validated and shown in a rich approval UI before saving. Requires user approval.",
                parameters: [
                    "rule_name": .init(type: "string", description: "Human-readable rule name"),
                    "is_enabled": .init(type: "boolean", description: "Whether the rule should be enabled immediately (optional, default true)", defaultValue: .bool(true)),
                    "condition_logic": .init(type: "string", description: "How to combine conditions", enumValues: ["all", "any"], defaultValue: .string("all")),
                    "conditions": .init(
                        type: "array",
                        description: "Array of condition objects. Supported types: content_contains{text}, content_matches{text}, content_type{content_type}, source_app{text}, content_length{compare_op,length}, has_custom_title{}.",
                        items: .init(type: "object")
                    ),
                    "actions": .init(
                        type: "array",
                        description: "Array of action objects. Supported types: add_tag{value}, mark_sensitive{}, auto_delete{minutes}, transform{transform}, script_plugin{plugin_id}, ai_prompt{prompt}, ignore{}.",
                        items: .init(type: "object")
                    )
                ],
                required: ["rule_name", "conditions", "actions"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "list_smart_rules",
                description: "List saved Deck Smart Rules by metadata only. Optional keyword search over rule names.",
                parameters: [
                    "query": .init(type: "string", description: "Optional keyword filter over rule_name"),
                    "limit": .init(type: "integer", description: "Max items to return (optional, default 30, max 100)", defaultValue: .number(30))
                ],
                required: []
            ),
            AIToolDefinition(
                name: "read_smart_rule",
                description: "Read one saved Deck Smart Rule with full conditions and actions by rule_id.",
                parameters: [
                    "rule_id": .init(type: "string", description: "Target Smart Rule UUID")
                ],
                required: ["rule_id"]
            ),
            AIToolDefinition(
                name: "modify_smart_rule",
                description: "Modify an existing Deck Smart Rule. Supports full replacement via new_rule or partial field updates. The updated rule is validated and shown in approval UI before saving. Requires user approval.",
                parameters: [
                    "rule_id": .init(type: "string", description: "Target Smart Rule UUID"),
                    "new_rule": .init(type: "object", description: "Optional full replacement object. Uses the same fields as generate_smart_rule: rule_name, is_enabled, condition_logic, conditions, actions."),
                    "rule_name": .init(type: "string", description: "Optional new rule name"),
                    "is_enabled": .init(type: "boolean", description: "Optional enabled state"),
                    "condition_logic": .init(type: "string", description: "Optional condition combination mode", enumValues: ["all", "any"]),
                    "conditions": .init(
                        type: "array",
                        description: "Optional full replacement for conditions. Supported types: content_contains{text}, content_matches{text}, content_type{content_type}, source_app{text}, content_length{compare_op,length}, has_custom_title{}.",
                        items: .init(type: "object")
                    ),
                    "actions": .init(
                        type: "array",
                        description: "Optional full replacement for actions. Supported types: add_tag{value}, mark_sensitive{}, auto_delete{minutes}, transform{transform}, script_plugin{plugin_id}, ai_prompt{prompt}, ignore{}.",
                        items: .init(type: "object")
                    )
                ],
                required: ["rule_id"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "delete_smart_rule",
                description: "Delete an existing Deck Smart Rule by rule_id. Requires user approval.",
                parameters: [
                    "rule_id": .init(type: "string", description: "Target Smart Rule UUID")
                ],
                required: ["rule_id"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "web_search",
                description: "Search the web for real-time information. Returns summarized results from relevant web pages. Use when you need up-to-date information beyond your knowledge cutoff, or need to verify current facts. No user approval required.",
                parameters: [
                    "query": .init(type: "string", description: "The search query. Be specific and include relevant keywords. For recent events, include the current year."),
                    "num_results": .init(type: "integer", description: "Number of results to return (default 8, max 20)", defaultValue: .number(8))
                ],
                required: ["query"]
            ),
            AIToolDefinition(
                name: "web_fetch",
                description: "Fetch content from a URL and return it as readable markdown or plain text. Use when you need to read a specific web page. No user approval required.",
                parameters: [
                    "url": .init(type: "string", description: "The fully-formed URL to fetch (must start with http:// or https://)"),
                    "format": .init(type: "string", description: "Output format", enumValues: ["markdown", "text"], defaultValue: .string("markdown"))
                ],
                required: ["url"]
            )
        ]
    }

    func smartRuleToolDefinitions() -> [AIToolDefinition] {
        let allowed: Set<String> = [
            "search_clipboard",
            "write_clipboard",
            "delete_clipboard",
            "list_script_plugins",
            "read_script_plugin",
            "read_skill_detail",
            "run_script_transform",
            "web_search",
            "web_fetch"
        ]
        return defaultToolDefinitions().filter { allowed.contains($0.name) }
    }
}
