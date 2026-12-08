---
title: deckclip 命令行
description: 在终端中与 AI 对话、搜索和更改剪贴板历史，以及编写脚本。
---

使用 `deckclip` 可在终端中访问剪贴板历史、与 AI 对话，以及在脚本中使用 Deck。`deckclip` 与 Deck 共享账户、模型、操作权限和对话。

## 安装和启用

`deckclip` 随 Deck 一起安装。首次打开 Deck 时，它会链接到 `/usr/local/bin`；如果该位置不可写入，则链接到 `~/.local/bin`。

1. 在 Deck 中打开 **设置 › Deck CLI**。
2. 打开 **启用 Deck CLI**。
3. 打开新的终端窗口，然后运行 `deckclip`。

使用 `deckclip` 时，Deck 必须处于打开状态。

## 开始使用

| 命令 | 说明 |
|---|---|
| `deckclip` | 开始对话。 |
| `deckclip -p "查找我的航班号"` | 提问并输出回复。 |
| `git diff \| deckclip -p "撰写提交信息" --copy` | 将命令的输出发送给 AI，并复制回复。 |
| `deckclip search app:Safari 发票` | 搜索剪贴板历史。 |
| `deckclip pick` | 选择一条记录并输出。 |

若要查看所有命令，请运行 `deckclip -h`。若要查看某个命令的帮助，请运行 `deckclip help <命令>`。若要检查与 Deck 的连接，请运行 `deckclip health`。

## 对话

| 命令 | 说明 |
|---|---|
| `deckclip` | 开始新对话。你可以在命令后输入第一条消息：`deckclip "解释此错误"`。 |
| `deckclip -c` | 继续最近的对话。 |
| `deckclip -r` | 从列表中选择要继续的对话。若要继续特定对话，请使用 `deckclip -r <id>`。 |

新对话会显示建议和最近的对话。按 **↓** 可选择其中一项。AI 回复时，你可以输入下一条消息，它会在回复完成后发送。

### 撰写消息

| 按键 | 说明 |
|---|---|
| `/` | 显示命令。按 **⌃P** 可显示所有操作。 |
| `@` | 提及剪贴板记录。 |
| `!` | 运行命令并附加输出。 |
| **⇧Return**、**⌥Return** 或 **⌃J** | 换行。你也可以输入 `\`，然后按 **Return**。 |
| **↑** 和 **↓** | 浏览以往的消息。按 **⌃R** 可搜索。 |
| **⌃V** | 粘贴图片。你也可以将文件和文件夹拖到窗口中。 |
| **⌃G** | 在 `VISUAL` 或 `EDITOR` 指定的编辑器中撰写。 |
| **⌃S** | 暂存或恢复消息。 |
| **⇧Tab** | 切换操作权限。 |
| **Esc** | 停止回复。 |
| **?** | 显示键盘快捷键。 |
| **⌃D**，或连按两次 **⌃C** | 退出。 |

### 浏览对话

| 按键 | 说明 |
|---|---|
| **Page Up** 和 **Page Down** | 滚动。按 **⌥↑** 或 **⌥↓** 可跳到上一个或下一个问题。 |
| **Tab** | 使用方向键浏览。按 **Return** 可展开工具或编辑消息，按 **C** 可复制，按 **Esc** 可返回。 |
| **⌃F** | 在对话中查找。 |
| **⌃O** | 显示或隐藏所有详细信息。 |
| 连按两次 **Esc** | 编辑并重新发送消息。 |

你也可以使用鼠标滚动、点击工具以显示详细信息，以及拖移以复制文本。若要使用终端自带的选择功能，请在拖移时按住 **⌥** 或 **⇧**。

AI 请求批准时，按 **1** 可允许，按 **2** 可在此对话中始终允许，按 **3** 可拒绝并提供反馈，按 **Esc** 可拒绝。

### 命令

| 命令 | 说明 |
|---|---|
| `/new` | 开始新对话。 |
| `/resume` | 继续以往的对话。 |
| `/model [名称]` | 更改模型和思考强度。 |
| `/permissions` | 更改操作权限。请参阅 [哪些操作需要批准](ai-assistant.md#哪些操作需要批准)。 |
| `/compact [重点]` | 为对话生成摘要以释放上下文。 |
| `/copy` | 复制最后一条回复。 |
| `/retry` | 重新生成最后一条回复。 |
| `/edit` | 编辑并重新发送消息。 |
| `/find` | 在对话中查找。 |
| `/details` | 显示或隐藏所有详细信息。 |
| `/attach [路径]` | 附加文件或文件夹。 |
| `/paste` | 附加剪贴板内容。 |
| `/editor` | 在编辑器中撰写。 |
| `/export [文件]` | 将对话导出为 Markdown。 |
| `/rename [标题]` | 重命名对话。 |
| `/usage` | 显示订阅用量。 |
| `/login` | 管理 AI 账户。 |
| `/sound` | 打开或关闭完成提示音。 |
| `/help` | 显示键盘快捷键。 |
| `/quit` | 退出。 |

## 单次提问

使用 `-p` 可输出回复并退出。管道输入会附加到问题。

```sh
cat error.log | deckclip -p "解释此错误"
deckclip -c -p "提供修复方法"
```

以下选项适用于 `-p`。除最后四行外，它们也适用于对话。

| 选项 | 说明 |
|---|---|
| `-m <模型>` | 要使用的模型：ID 或部分名称。默认模型保持不变。 |
| `-e <强度>` | 思考强度，例如 `low`、`high` 或 `auto`。 |
| `--permissions <模式>` | 操作权限：`ask`、`auto` 或 `full`。`-y` 与 `full` 相同。 |
| `--tools <名称>` | AI 可以使用的工具，以逗号分隔。若不使用工具，请输入 `--tools ""`。 |
| `--system <文本>` | 给 AI 的附加指令。 |
| `--clip <记录>` | 附加剪贴板记录。`@1` 为最新记录。 |
| `-f <路径>` | 附加文本、PDF、Word 或图片文件，或者 [文件夹](ai-assistant.md#文件夹)。 |
| `--copy`、`--save` | 复制回复，或将其保存到剪贴板历史。 |
| `-o json` | 以 JSON 格式输出回复、对话和未允许的操作。 |
| `-o stream-json` | 每行输出一个 JSON 事件。最后一个事件为 `result`。 |
| `-q` | 仅输出回复。默认情况下，进度显示在标准错误中。 |

如果操作需要批准，`deckclip` 会在终端中询问。在定时任务等无法询问的环境中，该操作不会执行。

### 后台回复

```sh
deckclip -b --notify "总结本周复制的内容"
deckclip chats wait
```

使用 `-b` 可在后台生成回复。使用 `--notify` 可在完成时收到通知。

| 命令 | 说明 |
|---|---|
| `deckclip chats` | 列出对话。若要搜索，请使用 `deckclip chats list <搜索词>`。 |
| `deckclip chats wait [对话]` | 等待回复并输出。 |
| `deckclip chats show [对话]` | 输出对话内容。 |
| `deckclip chats stop [对话]` | 停止正在生成的回复。 |
| `deckclip chats rename <对话> <标题>` | 重命名对话。 |
| `deckclip chats delete <对话>…` | 删除对话。使用 `-y` 可跳过确认。 |

使用对话 ID 或其开头部分指定对话。省略时，使用最近的对话。

## 剪贴板历史

| 命令 | 说明 |
|---|---|
| `deckclip list` | 列出最近的记录。 |
| `deckclip search <搜索词>` | 搜索剪贴板历史。 |
| `deckclip get [记录]` | 输出完整内容。使用 `-o <文件>` 可保存到文件。 |
| `deckclip pick [搜索词]` | 选择一条记录并输出。使用 `-c` 可改为复制。 |
| `deckclip copy [记录]` | 将记录复制到剪贴板。使用 `--plain` 可移除格式。 |
| `deckclip read` | 输出最新记录。 |
| `deckclip write [文本]` | 将文本保存到剪贴板历史。省略文本时，从标准输入读取。 |
| `deckclip watch` | 持续输出新复制的内容。 |
| `deckclip tag <记录>…` | 使用 `-t <标签>` 设置标签，使用 `--title <标题>` 设置标题。使用 `-t ""` 可移除标签。 |
| `deckclip tags` | 列出标签。 |
| `deckclip delete <记录>…` | 删除记录。使用 `-y` 可跳过确认。 |
| `deckclip paste <1-9>` | 将面板中的记录粘贴到当前 App。 |
| `deckclip panel toggle` | 显示或隐藏面板。 |

使用 ID 指定记录，或使用 `@1` 表示最新记录，`@2` 表示前一条记录。`list` 和 `search` 会显示 ID。

```sh
deckclip write --tag 工作 --title "会议" < notes.txt
deckclip tag @1 @2 -t 工作
deckclip get 1042 -o screenshot.png
deckclip paste 2 --plain --target com.apple.TextEdit
```

- 使用 `write -c` 可同时复制文本，使用 `write --raw` 可跳过智能规则。暂停记录时，无法保存文本。
- 使用 `paste --target` 可通过 Bundle ID 指定要粘贴到的 App。

### 搜索和过滤

`search` 支持面板中的 [搜索规则](../reference/search-syntax.md)，例如 `app:Safari` 和 `type:url`。如果以排除规则开头，请添加斜杠：`/-app:Terminal`。

```sh
deckclip search "app:Safari+Chrome date:last week 发票"
deckclip search -m semantic "去东京的航班"
```

使用 `-m` 选择搜索模式：`mixed`（默认）、`exact`、`fuzzy`、`regex` 或 `semantic`。没有结果时，退出码为 1。

以下选项适用于 `list` 和 `search`：

| 选项 | 说明 |
|---|---|
| `--type <类型>` | 按类型过滤：`text`、`url`、`code`、`image`、`file`、`color` 或 `lan`（从其他 Mac 接收）。 |
| `--app <名称>` | 按来源 App 过滤。 |
| `--date <日期>` | 按日期过滤：`today`、`yesterday`、`7d`、`2w` 或 `2026-12-01` 等日期。 |
| `--lang <语言>` | 按编程语言过滤。 |
| `-n <数量>` | 结果的最大数量。默认为 20。 |
| `--before <id>` | 列出早于此记录的内容。仅适用于 `list`。 |

### 在脚本中使用

在管道中，`list` 和 `search` 为每条记录输出一行，并以制表符分隔 ID、类型、App、时间和文本。

```sh
deckclip list --type url -n 50 | cut -f5
deckclip list --format '{app}: {line}'
deckclip list --type file -0 | xargs -0 ls -l
deckclip watch --format '{time} {line}' >> copied.log
```

使用 `--format` 可设置输出格式：`{id}`、`{type}`、`{app}`、`{time}`、`{date}`、`{title}`、`{text}` 和 `{line}`（单行文本）。使用 `-0` 可输出以 NUL 字符分隔的完整内容。

### 转换文本

```sh
deckclip transform
pbpaste | deckclip transform json_format
deckclip transform base64_decode "aGVsbG8="
```

省略名称时，`transform` 会列出内置转换和 [脚本插件](smart-rules.md)。转换在你的 Mac 上进行，不使用 AI。

## 账户和模型

| 命令 | 说明 |
|---|---|
| `deckclip login` | 管理 AI 账户。使用 `--status` 可显示账户状态。 |
| `deckclip login <账户>` | 连接 `claude`、`chatgpt`、`cursor`、`gemini`、`anthropic`、`openai`、`openrouter`、`compatible` 或 `local`。 |
| `deckclip logout <账户>` | 移除账户。 |
| `deckclip model [名称]` | 更改默认模型和思考强度。使用 `-l` 可列出可用模型。 |
| `deckclip usage` | 显示订阅用量。 |

在脚本中，通过标准输入提供 API 密钥：

```sh
deckclip login openai --key-stdin < key.txt
deckclip login local --client ollama --base-url http://127.0.0.1:11434
deckclip model sonnet -e high
```

## JSON、退出码和环境变量

所有命令都支持 `--json`。结果写入标准输出，错误写入标准错误：

```json
{"ok":true,"data":{"text":"hello"}}
{"ok":false,"error":"找不到此剪贴板记录。","code":"NOT_FOUND"}
```

| 退出码 | 说明 |
|---|---|
| 0 | 成功。 |
| 1 | 失败或没有结果。 |
| 2 | 命令或选项无效。 |
| 3 | 无法连接 Deck。 |
| 4 | 未连接 AI 账户。 |
| 5 | 未获得批准或未通过身份验证。 |
| 130 | 已中断。 |

| 变量 | 说明 |
|---|---|
| `DECKCLIP_LANG` | 显示语言，例如 `en` 或 `zh`。默认使用 Deck 的语言。 |
| `DECKCLIP_MODEL` | 要使用的模型，与 `-m` 相同。 |
| `DECKCLIP_DISABLE_COMPLETION_SOUND` | 设为 `1` 可关闭完成提示音。 |
| `NO_COLOR` | 关闭颜色。 |

若要启用 shell 补全，请使用 `deckclip completion` 并指定 `bash`、`zsh`、`fish`、`elvish` 或 `powershell`。对于 zsh，将脚本保存到 `fpath` 中的文件夹：

```sh
deckclip completion zsh > ~/.zfunc/_deckclip
```

若要将 Deck 连接到其他 AI App，请参阅 [MCP](mcp.md)。

## 安全

`deckclip` 通过本地套接字与 Deck 通信，只有你的用户账户可以访问。Deck 和 `deckclip` 会互相验证，并为每条消息签名。签名密钥在每次打开 Deck 时重新生成，且不会传输。

启用安全模式后，从命令行读取剪贴板历史需要验证身份。请参阅 [隐私与安全](../guides/privacy.md)。API 密钥保存在钥匙串中，`deckclip` 无法读取。
