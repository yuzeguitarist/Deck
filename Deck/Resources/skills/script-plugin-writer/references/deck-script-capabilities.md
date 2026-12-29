# Deck Script Plugin Capability Boundaries (based on ScriptPluginService.swift)

This document describes the currently available capabilities and limits of Deck JavaScript script plugins to help avoid common pitfalls.

## 1) Core Execution Model

- Plugin directory: `~/.deck/scripts/<plugin-id>/`
- Must include `manifest.json` and a main script file (usually `index.js`)
- The main script must define `transform(input)` and return a string
- Each execution creates a new JSContext (isolated runtime)

## 2) File And Size Limits

- `manifest.json` max size: about 64 KB
- Script file max size: about 1 MB
- Script paths cannot escape the plugin directory (prevents path traversal)

## 3) Input, Output, And Timeout

- Input length is limited by `DeckUserDefaults.scriptMaxInputLength`
- Output length is limited by `Const.scriptMaxOutputLength`
- Execution timeout is controlled by `DeckUserDefaults.scriptTimeout`
- On timeout, the script is interrupted; for long loops, proactively call `Deck.shouldStop()` or `Deck.checkInterrupt()`

## 4) Built-in Available Capabilities

- `Deck.detectURLs(text)`: Extract URLs
- `Deck.detectEmails(text)`: Extract emails
- `Deck.writeClipboard(text)` returns its string and requests a plain text clipboard write. Only a Smart Rule handling a single, current text copy on this Mac can apply the last request after the transform succeeds. Sensitive content and decoded hidden messages are excluded. Declare `"clipboardWrite": true` in `permissions`, save the script, then ask the user to allow clipboard writes in Script Plugins settings. Without permission, the return value still goes to history. Tests, CLI transforms and AI tool calls do not apply the request.
- `btoa(text)` / `atob(text)`: Base64 encode/decode
- `console.log/warn/error(...)`: Logging

## 5) Network Capability (fetch)

`fetch` is available only when both conditions are met:

1. `manifest.json` declares `permissions.network = true`
2. The user has authorized network access for this plugin in Deck

Network constraints:

- Only `http/https` is allowed
- Request timeout is constrained (tied to script timeout with an upper bound)
- Single response body size has an upper limit (about 2 MB)
- Uses an isolated session; no reuse of main app cookies/cache

## 6) Explicitly Not Supported

- No local filesystem read/write APIs
- No system command execution
- Do not assume full browser runtime behavior (for example, native async Promise fetch semantics)
