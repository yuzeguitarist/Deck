---
title: MCP
description: Let AI tools such as Claude Desktop, Cursor, Codex and OpenCode use your Deck clipboard history.
---

MCP (Model Context Protocol) connects AI apps to programs on your Mac. After you connect Deck, an AI app can read, search and change your clipboard history, convert text and run script plugins.

## Set up

1. Install `deckclip` and turn on **Settings › Deck CLI › Enable Deck CLI**. See [The deckclip command line](cli.md).
2. Run `deckclip mcp` in a terminal. It finds the supported apps you have installed and lets you choose which to configure.
3. Restart the AI tool.

To preview or write the configuration for one client yourself:

```sh
deckclip mcp setup --client cursor
deckclip mcp setup --client cursor --write
```

Without `--write`, the command only prints the configuration. With `--write`, it adds Deck to the client's file and keeps a backup of the old file. `--client` defaults to `all`. `--path <file>` changes the file, for one client at a time, and `--command <cmd>` changes how the client launches `deckclip`.

| Client | `--client` | Configuration file |
|---|---|---|
| Claude Desktop | `claude-desktop` | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Cursor | `cursor` | `~/.cursor/mcp.json` |
| Codex | `codex` | `~/.codex/config.toml` |
| OpenCode | `opencode` | `~/.config/opencode/opencode.json` |

Claude Desktop and Cursor receive this entry:

```json
{
  "mcpServers": {
    "deck": {
      "command": "deckclip",
      "args": ["mcp", "serve"]
    }
  }
}
```

Codex receives:

```toml
[mcp_servers.deck]
command = "deckclip"
args = ["mcp", "serve"]
```

OpenCode receives an entry named `deck` under `mcp` with `"type": "local"` and the command `deckclip mcp serve`.

## Tools

| Tool | What it does | Changes data |
|---|---|---|
| `deck_health_status` | Checks that Deck is reachable. | No |
| `deck_read_latest_clipboard` | Reads the latest item. | No |
| `deck_list_clipboard_items` | Lists recent items (`limit`, default 20). Use `before` to list items older than the specified one. | No |
| `deck_search_clipboard_items` | Searches clipboard history (`query`, `mode`, `limit`). Supports [search rules](../reference/search-syntax.md) such as `app:Safari`. | No |
| `deck_read_clipboard_item` | Reads the full text of an item (`item_id`). Long text is shortened in lists and search results. | No |
| `deck_search_clipboard_history` | Searches history with AI (`query`, `mode`, `limit`). | No |
| `deck_transform_clipboard_text` | Transforms text with AI (`prompt`, `text`, `plugin`). Uses the latest item if `text` is empty. | No |
| `deck_list_transforms` | Lists the built-in text transforms. | No |
| `deck_run_transform` | Converts text with a built-in transform (`transform`, `input`). | No |
| `deck_list_tags` | Lists the tags. | No |
| `deck_list_script_plugins` | Lists installed script plugins (`query`, `limit`). | No |
| `deck_read_script_plugin` | Reads a plugin's manifest and main file (`plugin_id`). | No |
| `deck_write_clipboard_text` | Saves text to clipboard history (`text`, `tag`, `title`). Use `copy` to also copy it and `raw` to skip smart rules. | Yes |
| `deck_update_clipboard_items` | Sets the tag or title of items (`item_ids`, `tag`, `title`). | Yes |
| `deck_copy_clipboard_item` | Copies an item to the clipboard (`item_id`, `plain`). | Yes |
| `deck_run_script_transform` | Runs a script plugin on text (`plugin_id`, `input`). | Runs code |

The AI tools use the provider you set up in Deck.

## Check and clean up

```sh
deckclip mcp tools
deckclip mcp doctor
deckclip mcp cleanup --dry-run
```

- `tools` lists the tools and their parameters.
- `doctor` checks that Deck is reachable and shows the status of each client's configuration.
- `cleanup` stops `deckclip mcp serve` processes that have been running longer than `--idle-hours` (default 2). Use `--dry-run` to list them without stopping them.

## Permissions

An MCP client gets the same access as the `deckclip` command line, with no extra approval prompt for each call. Because of that:

- Deck must be running and **Enable Deck CLI** must be on.
- When security mode is on, reading history asks you to authenticate.
- Writing fails while recording is paused.
- `deck_run_script_transform` refuses plugins that need network access you have not authorized.

The MCP tools cannot delete items or create, change or delete plugins and rules. Only Deck's own AI chat can, and it asks you first. See [AI assistant](ai-assistant.md).

> [!IMPORTANT]
> Anything an AI tool reads from your history goes to that tool's provider. Turn MCP on only for clients you trust.
