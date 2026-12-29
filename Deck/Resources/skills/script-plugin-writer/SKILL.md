---
name: script-plugin-writer
description: Guidance for writing JavaScript script plugins that follow Deck conventions, including context, standard patterns, and examples.
---

# script-plugin-writer

## When To Use

Use this skill when the user wants to build a Deck script plugin and needs:
- Plugin directory and file structure guidance
- `manifest.json` authoring rules
- `index.js` `transform(input)` authoring rules
- Example plugin code (local processing or network-based processing)

This is a documentation-oriented skill. It does not create new skills and does not provide executable Python script capabilities.

## Output Requirements

The response should include at least:
1. Purpose summary (what problem this plugin solves)
2. A `manifest.json` example
3. An `index.js` example (must include `transform(input)`)
4. Permission notes (especially network permission)
5. Usage tips (overwrite conflicts, authorization, troubleshooting)

## Plugin Structure

Standard layout:

```text
<plugin-id>/
  manifest.json
  index.js
```

Minimal `manifest.json` example:

```json
{
  "name": "Sample Plugin",
  "description": "Processes input text",
  "author": "Deck User",
  "version": "1.0.0",
  "main": "index.js",
  "icon": "wand.and.stars",
  "permissions": {
    "network": false
  }
}
```

Minimal `index.js` example:

```js
function transform(input) {
  return String(input || "");
}
```

## Built-in Deck Capabilities

- `Deck.detectURLs(text)`: Extracts URLs and returns newline-joined text
- `Deck.detectEmails(text)`: Extracts emails and returns newline-joined text
- `Deck.writeClipboard(text)` requests a plain text clipboard write in a Smart Rule and returns the same string. Use `return Deck.writeClipboard(result)` only when the user wants to paste the result directly.
- `btoa(text)` / `atob(text)`: Base64 encode/decode
- `console.log/warn/error(...)`: Logging
- `fetch(url, options)`: Network requests (available only after declaring and authorizing network permission)

Note: `fetch` in Deck's script runtime is a synchronous wrapper. Do not assume browser-native async Promise fetch behavior for complex chaining.

## Permission And Safety Rules

1. Network disabled by default  
`permissions.network` should default to `false`.

2. Enabling network requires both conditions  
- Declare `"network": true` in `manifest.json`
- The user explicitly authorizes network permission for this plugin in Deck UI

3. Warn on overwrite conflicts  
If a plugin directory with the same name exists, remind the user to choose overwrite or save-as to avoid accidental replacement.

4. Local file access is not available  
Script plugins do not provide local filesystem read/write APIs, and they cannot execute system commands.

5. Clipboard writes require `permissions.clipboardWrite: true` in the manifest and **Allow Clipboard Writes** in **Settings › Script Plugins** for the current script. Only a successful Smart Rule on the current copy can apply the request. The script must still return a string.

## Quality Checklist

- `manifest.json` is valid JSON
- `main` points to an existing script file
- `index.js` contains `transform(input)` and returns a string
- No infinite loops; for long loops, use `Deck.shouldStop()` or `Deck.checkInterrupt()`
- Error paths return readable messages

## Example Files

- Local text processing example: `examples/basic-transform.js`
- Network request example: `examples/network-fetch.js`
- Capability boundary notes: `references/deck-script-capabilities.md`

## Deck AI Tools (create / edit / delete)

These are the host tools the model uses to persist plugins. Exact JSON field names come from the tool schema; this section is the **how-to** so it does not need to live in the system prompt.

### generate_script_plugin

- **What it does**: writes a new plugin directory from `manifest_json` + main `script_code` (typically `index.js` body). Deck runs **native JSON/JavaScript preflight** before it saves the plugin; on failure you get diagnostics to fix and retry.
- **`plugin_id`**: use only lowercase ASCII `[a-z0-9._-]` up to 64 chars. If unsure, omit `plugin_id` and set `plugin_name`; let the tool generate a safe id.
- **`manifest_json`**: valid JSON; `main` should be a simple filename like `index.js` (no path traversal).
- **`script_code`**: must define `transform(input)` and return a string. Default `requires_network` to false unless the user clearly needs network.
- **Disallowed patterns**: no `fs`, `child_process`, `eval`, `Function` constructor, or similar in generated code.
- **Already exists**: set `overwrite=true` only to replace that very plugin. Deck asks the user before it does.

### modify_script_plugin

Patch format (apply_patch style):

1. Must include `*** Begin Patch` and `*** End Patch`.
2. Use hunks: `*** Update File: <path>`, `*** Add File: <path>`, `*** Delete File: <path>`.
3. Update hunks: `@@` context, lines prefixed with space / `+` / `-`.
4. Paths must stay inside the plugin directory (no `..`, no absolute paths).
5. Intended for incremental edits, not dumping an entire plugin as one “patch overwrite”.

Deck applies the patch in a **temporary copy** and runs preflight before it saves the plugin. If apply or preflight fails, read the error, fix the patch or code, and retry once with a revised patch.

### delete_script_plugin

- **Destructive**: removes the whole plugin folder for that `plugin_id`.
- Confirm the correct `plugin_id` (e.g. `list_script_plugins` first) before calling.
