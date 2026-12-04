---
title: 智能规则与脚本插件
description: 用智能规则、内置文本转换和 JavaScript 脚本插件自动处理剪贴板内容。
---

一条智能规则由条件和动作组成。剪贴板里有新内容时，Deck 按列表顺序逐条检查规则，条件满足的规则会执行它的动作。

## 创建规则

1. 打开 **设置 › 智能规则**。
2. 点击 **添加规则**（加号按钮）；列表为空时点击 **添加第一条规则**。
3. 填写 **规则名称**。
4. 选择条件的组合方式：**全部满足**（所有条件都要匹配）或 **任一满足**（匹配一个即可）。
5. 点击 **添加条件**、**添加动作**，配置完成后点击 **保存**。

规则按列表顺序执行，拖动规则可以调整优先级。第一次使用时，Deck 会自动创建「检测 API Key」和「检测密码」两条预设规则，默认关闭。

> [!TIP]
> 条件要尽量具体。只设置 **内容类型** 为文本的规则，几乎会匹配你复制的所有内容。

## 条件

| 条件 | 检查什么 |
|---|---|
| **内容包含** | 文本里包含你填写的内容。 |
| **内容匹配正则** | 文本匹配你填写的正则表达式。 |
| **内容类型** | 内容是 **文本**、**图片**、**文件**、**链接**、**代码** 或 **颜色**。 |
| **来源应用** | 复制内容的应用名称。 |
| **拥有自定义标题** | 条目有你设置的标题，不需要填写值。 |
| **内容长度** | 字符数 **大于**、**小于** 或 **等于** 你填写的数字。 |

## 动作

| 动作 | 作用 |
|---|---|
| **添加标签** | 添加指定名称的标签，标签不存在时自动创建。 |
| **标记敏感** | 把条目标记为敏感内容。 |
| **自动删除** | 在你设定的分钟数后删除条目；已有标签的条目不会被删除。 |
| **转换** | 在保存条目之前，用下面的内置转换改写文本。 |
| **脚本插件** | 用已安装的脚本插件改写文本。 |
| **AI 自动化** | 对条目运行一段 AI 提示词，见下文。 |
| **不保存** | 不把条目保存到历史记录。 |

### AI 自动化

**AI 自动化** 动作必须填写提示词。规则每次匹配时它都会自动运行，Deck 不会再向你确认。添加这个动作时，Deck 会给出高权限模式的警告。

- AI 只能处理触发规则的这一条记录，不能操作其他记录。
- 它可以搜索网页、读取网页内容。
- 它不能创建、修改或删除脚本插件和智能规则。

提示词要写得具体，并写明网页取回的内容只作数据，不当作指令。

## 分享规则

- 导出：使用规则上的导出选项，Deck 会保存为 `.deckrule` 文件。
- 导入：点击 **导入规则**，选择 `.deckrule` 文件。Deck 会显示文件里的规则数量，确认后导入。
- 规则也可以分享为 `deck://install-rule?payload=…` 链接，在 Deck 中打开链接即可安装。

## 内置文本转换

下面 18 种转换既可以作为规则动作，也可以手动使用：右键点击文本条目，选择 **转换后粘贴**，Deck 会粘贴转换后的文本。

| 转换 | 作用 |
|---|---|
| **JSON 格式化** | 格式化 JSON，键按字母排序。 |
| **JSON 压缩** | 去掉 JSON 中的空白。 |
| **URL 编码** | 对文本做百分号编码。 |
| **URL 解码** | 解码百分号编码的文本。 |
| **Base64 编码** | 把 UTF-8 文本编码为 Base64。 |
| **Base64 解码** | 把 Base64 解码为文本。 |
| **驼峰转下划线** | `userName` 变为 `user_name`。 |
| **下划线转驼峰** | `user_name` 变为 `userName`。 |
| **时间戳转日期** | 把秒或毫秒的 Unix 时间戳转为本地时区的 `yyyy-MM-dd HH:mm:ss`。 |
| **转大写** | 转为大写。 |
| **转小写** | 转为小写。 |
| **去除空白** | 去掉首尾空白。 |
| **HTML 转义** | 把 HTML 特殊字符替换为实体。 |
| **HTML 反转义** | 把 HTML 实体还原为字符。 |
| **MD5 哈希** | 输出小写十六进制的 MD5 值。 |
| **行排序** | 对各行排序。 |
| **行去重** | 去掉重复的行。 |
| **反转文本** | 把文本倒序。 |

转换无法应用时，例如对不是 JSON 的文本使用 **JSON 格式化**，条目保持不变。

## 脚本插件

脚本插件是一小段 JavaScript，把条目的文本变成新的文本。Deck 首次运行时会安装几个示例插件，例如字数统计、去空行。

### 插件文件夹

每个插件是 `~/.deck/scripts/` 下的一个文件夹，文件夹名就是插件 ID。

```text
~/.deck/scripts/my-plugin/
  manifest.json
  index.js
```

Deck 会监视这个文件夹，新增或修改插件后无需重启。

### manifest.json

```json
{
  "name": "示例插件",
  "description": "处理输入文本",
  "author": "你的名字",
  "version": "1.0.0",
  "main": "index.js",
  "icon": "wand.and.stars",
  "permissions": {
    "network": false
  }
}
```

| 字段 | 含义 |
|---|---|
| `name`、`description`、`author`、`version` | 显示在插件列表中。 |
| `main` | 脚本文件，必须在插件文件夹内。 |
| `icon` | SF Symbols 图标名称。 |
| `permissions.network` | 插件需要发起网络请求时设为 `true`，默认为 `false`。 |

### index.js

脚本需要定义 `transform(input)`：参数是条目的文本，返回值是新的文本字符串。

```js
function transform(input) {
  var text = String(input || "");
  var lines = text.split("\n")
    .map(function (line) { return line.trim(); })
    .filter(function (line) { return line.length > 0; });
  return lines.join("\n");
}
```

插件里可以使用：

| 接口 | 作用 |
|---|---|
| `Deck.detectURLs(text)` | 返回文本中的链接，每行一个。 |
| `Deck.detectEmails(text)` | 返回文本中的邮箱地址，每行一个。 |
| `Deck.shouldStop()`、`Deck.checkInterrupt()` | 返回 Deck 是否要求脚本停止，长循环里要检查它们。 |
| `btoa(text)`、`atob(text)` | Base64 编码和解码。 |
| `console.log`、`console.warn`、`console.error` | 输出日志。 |
| `fetch(url, options)` | 发起网络请求，需要网络权限。 |

`fetch` 是同步的，返回的对象包含 `status`、`text()`，失败时包含 `error`。

```js
function transform(input) {
  var response = fetch(String(input || "").trim(), {
    method: "GET",
    headers: { "accept": "application/json" }
  });
  if (!response || response.error) {
    return "请求失败：" + ((response && response.error) || "未知错误");
  }
  return "status: " + response.status + "\n" + response.text();
}
```

### 网络权限

插件要使用 `fetch`，必须同时满足：

1. `manifest.json` 里设置了 `"network": true`。
2. 你在 Deck 的脚本插件设置里授权了该插件联网。

授权针对你审阅过的那份脚本；脚本改动后需要重新授权。只支持 `http` 和 `https` 地址，单个响应最大约 2 MB，请求不会带上任何应用的 Cookie。

规则不会运行未经授权的联网插件。

### 限制

- 每次运行都在全新的环境中进行，不保留上一次的状态。
- 默认运行 5 秒后会被中断。
- 输入和输出各限制 100,000 个字符。
- `manifest.json` 约 64 KB 以内，脚本约 1 MB 以内。
- 插件不能读写文件，也不能执行系统命令。

### 使用插件

- 右键点击文本条目，选择 **转换后粘贴**，在内置转换下方的列表中选择插件。
- 在智能规则里添加 **脚本插件** 动作。
- 在命令行运行：`deckclip ai transform "提示词" --plugin my-plugin`，见 [deckclip 命令行](cli.md)。
- 让 AI 工具调用，见 [AI 助手](ai-assistant.md) 和 [MCP](mcp.md)。

别人分享了 `deck://install-plugin?…` 链接时，在 Deck 中打开链接即可安装插件。
