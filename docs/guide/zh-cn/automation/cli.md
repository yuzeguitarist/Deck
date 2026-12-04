---
title: deckclip 命令行
description: 用 deckclip 在终端里读取、写入、粘贴剪贴板内容，并调用 AI。
---

`deckclip` 是一个命令行工具，可以在终端和脚本里控制 Deck。

## 安装与启用

`deckclip` 随 Deck 一起提供。Deck 启动时会把 `deckclip` 链接到 `/usr/local/bin`，无法写入时改用 `~/.local/bin`。第一次启动 Deck 后，新开一个终端窗口即可使用。

然后在 Deck 里启用：

1. 打开 **设置 › Deck CLI**。
2. 打开 **启用 Deck CLI**（允许 deckclip 命令行工具与 Deck 通信）。

这个开关默认关闭，并且需要 Deck 正在运行。该页面还列出了快速上手的命令。

## 快速上手

```sh
deckclip version
deckclip health
echo "hello" | deckclip write
deckclip read
```

`deckclip health` 用来测试命令行能否连上 Deck。运行 `deckclip -h` 或 `deckclip <命令> --help` 查看内置帮助。在终端里直接运行 `deckclip`，会进入交互式聊天。

## 命令

| 命令 | 作用 |
|---|---|
| `deckclip health` | 检查与 Deck 的连接。 |
| `deckclip write [TEXT]` | 把文本写入历史记录；省略 `TEXT` 时从标准输入读取。 |
| `deckclip read` | 输出最近一条记录的文本。 |
| `deckclip paste <1-9>` | 粘贴面板中的第 1 到 9 项。 |
| `deckclip panel toggle` | 显示或隐藏面板。 |
| `deckclip ai run <PROMPT>` | 运行一段 AI 提示词。 |
| `deckclip ai search <QUERY>` | 用 AI 搜索历史记录。 |
| `deckclip ai transform <PROMPT>` | 用 AI 或脚本插件转换文本。 |
| `deckclip chat` | 在终端里开始交互式 AI 聊天。 |
| `deckclip login` | 在终端里配置 AI 服务商。 |
| `deckclip mcp` | 配置 MCP 客户端，见 [MCP](mcp.md)。 |
| `deckclip completion <shell>` | 输出 Shell 补全脚本。 |
| `deckclip version` | 输出版本号。 |

### write

```sh
deckclip write [TEXT] [--tag <名称>] [--tag-id <id>] [--raw]
```

- `--tag` 和 `--tag-id` 用名称或 ID 给条目加标签。
- `--raw` 跳过智能规则；不加时，规则和普通复制的内容一样生效。
- 记录处于暂停状态时，写入会失败。

```sh
echo "会议纪要" | deckclip write --tag work
```

### paste

```sh
deckclip paste <1-9> [--plain] [--target <bundle-id>]
```

`--plain` 以纯文本粘贴，`--target` 用 Bundle ID 指定要粘贴到的应用。

```sh
deckclip paste 2 --plain --target com.apple.TextEdit
```

### ai run

```sh
deckclip ai run <PROMPT> [--text <文本>] [--save] [--tag-id <id>]
```

输入文本来自 `--text` 或标准输入。`--save` 把结果存入历史记录，`--tag-id` 给它加标签。

```sh
deckclip ai run "总结这段话" --text "很长的文本……" --save
```

### ai search

```sh
deckclip ai search <QUERY> [--mode <模式>] [--limit <n>]
```

`--mode` 可以是 `auto`（默认）、`exact`、`fuzzy`、`regex`、`mixed` 或 `semantic`。`--limit` 默认为 10，最大为 50。

```sh
deckclip ai search "发票号码" --mode regex --limit 5
```

### ai transform

```sh
deckclip ai transform <PROMPT> [--text <文本>] [--plugin <插件 ID>]
```

文本来自 `--text` 或标准输入。加上 `--plugin` 时由脚本插件处理，见 [智能规则与脚本插件](smart-rules.md)。

```sh
cat draft.txt | deckclip ai transform "翻译成英文"
```

### mcp

```sh
deckclip mcp
deckclip mcp setup [--client <客户端>] [--write] [--path <文件>] [--command <命令>]
deckclip mcp tools
deckclip mcp doctor
deckclip mcp cleanup [--idle-hours <小时>] [--dry-run]
```

详见 [MCP](mcp.md)。

## JSON 输出

任何命令加上 `--json`，都会输出便于脚本解析的结果。

```sh
deckclip read --json
```

```json
{"ok":true,"data":{"text":"hello"}}
```

提示信息的格式是 `{"ok":true,"message":"…"}`。出错时，`{"ok":false,"error":"…"}` 写到标准错误，退出码为 1。

## 安全

`deckclip` 通过本机的套接字与 Deck 通信，只有你的用户账户能访问。Deck 只接受真正的 `deckclip` 程序发起的连接。开启生物识别保护后，从命令行读取历史记录前需要先验证身份，见 [隐私与安全](../guides/privacy.md)。

AI 命令使用你在 Deck 里配置的服务商，见 [AI 助手](ai-assistant.md)。
