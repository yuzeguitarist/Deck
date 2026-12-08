---
title: MCP
description: 让 Claude Desktop、Cursor、Codex、OpenCode 等 AI 工具使用你的 Deck 剪贴板历史。
---

MCP（Model Context Protocol）可将 AI App 连接到 Mac 上的程序。连接 Deck 后，AI App 可以读取、搜索和更改剪贴板历史，转换文本，以及运行脚本插件。

## 设置

1. 安装 `deckclip`，并打开 **设置 › Deck CLI › 启用 Deck CLI**，见 [deckclip 命令行](cli.md)。
2. 在终端运行 `deckclip mcp`。它会找出你已安装的受支持应用，由你选择要配置哪些。
3. 重启 AI 工具。

想自己预览或写入某个客户端的配置：

```sh
deckclip mcp setup --client cursor
deckclip mcp setup --client cursor --write
```

不加 `--write` 时只输出配置内容；加上后会把 Deck 写入客户端的配置文件，并备份原文件。`--client` 默认为 `all`。`--path <文件>` 可更改配置文件位置，一次只能用于一个客户端；`--command <命令>` 可更改客户端启动 `deckclip` 的方式。

| 客户端 | `--client` | 配置文件 |
|---|---|---|
| Claude Desktop | `claude-desktop` | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Cursor | `cursor` | `~/.cursor/mcp.json` |
| Codex | `codex` | `~/.codex/config.toml` |
| OpenCode | `opencode` | `~/.config/opencode/opencode.json` |

Claude Desktop 和 Cursor 写入的内容是：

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

Codex 写入的内容是：

```toml
[mcp_servers.deck]
command = "deckclip"
args = ["mcp", "serve"]
```

OpenCode 会在 `mcp` 下写入名为 `deck` 的条目，`"type"` 为 `"local"`，命令是 `deckclip mcp serve`。

## 工具

| 工具 | 作用 | 是否修改数据 |
|---|---|---|
| `deck_health_status` | 检查 Deck 能否连上。 | 否 |
| `deck_read_latest_clipboard` | 读取最近一条记录。 | 否 |
| `deck_list_clipboard_items` | 列出最近的记录（`limit`，默认 20）。使用 `before` 可列出早于指定记录的内容。 | 否 |
| `deck_search_clipboard_items` | 搜索剪贴板历史（`query`、`mode`、`limit`）。`query` 支持 `app:Safari` 等 [搜索规则](../reference/search-syntax.md)。 | 否 |
| `deck_read_clipboard_item` | 读取一条记录的完整文本（`item_id`）。列表和搜索结果中的长文本会截断。 | 否 |
| `deck_search_clipboard_history` | 用 AI 搜索历史（`query`、`mode`、`limit`）。 | 否 |
| `deck_transform_clipboard_text` | 用 AI 转换文本（`prompt`、`text`、`plugin`）；`text` 为空时使用最近一条记录。 | 否 |
| `deck_list_transforms` | 列出内置的文本转换。 | 否 |
| `deck_run_transform` | 使用内置转换处理文本（`transform`、`input`）。 | 否 |
| `deck_list_tags` | 列出标签。 | 否 |
| `deck_list_script_plugins` | 列出已安装的脚本插件（`query`、`limit`）。 | 否 |
| `deck_read_script_plugin` | 读取插件的清单和主文件（`plugin_id`）。 | 否 |
| `deck_write_clipboard_text` | 将文本保存到剪贴板历史（`text`、`tag`、`title`）。使用 `copy` 可同时复制，使用 `raw` 可跳过智能规则。 | 是 |
| `deck_update_clipboard_items` | 设置记录的标签或标题（`item_ids`、`tag`、`title`）。 | 是 |
| `deck_copy_clipboard_item` | 将记录复制到剪贴板（`item_id`、`plain`）。 | 是 |
| `deck_run_script_transform` | 对文本运行脚本插件（`plugin_id`、`input`）。 | 运行代码 |

使用 AI 的工具会用你在 Deck 里配置的服务商。

## 检查与清理

```sh
deckclip mcp tools
deckclip mcp doctor
deckclip mcp cleanup --dry-run
```

- `tools` 列出所有工具及其参数。
- `doctor` 检查 Deck 能否连上，并显示各客户端配置的状态。
- `cleanup` 停止运行时间超过 `--idle-hours`（默认 2 小时）的 `deckclip mcp serve` 进程；加上 `--dry-run` 只列出，不停止。

## 权限

MCP 客户端拥有和 `deckclip` 命令行相同的访问权限，每次调用不会再单独弹出确认。因此：

- Deck 必须在运行，并且 **启用 Deck CLI** 要处于打开状态。
- 开启生物识别保护后，读取历史记录需要你验证身份。
- 记录处于暂停状态时，写入会失败。
- `deck_run_script_transform` 会拒绝需要联网但你尚未授权的插件。

MCP 工具不能删除记录，也不能创建、修改或删除插件和规则。这些操作只有 Deck 自己的 AI 聊天能做，而且会先征求你的同意，见 [AI 助手](ai-assistant.md)。

> [!IMPORTANT]
> AI 工具从历史记录里读到的内容，会发送给该工具的服务商。只为你信任的客户端开启 MCP。
