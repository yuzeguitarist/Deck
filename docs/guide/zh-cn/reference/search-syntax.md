---
title: 搜索语法
description: 所有搜索规则、取值和组合方式，以及正则表达式。
---

## 组合关键词

用空格分隔多个关键词，可按任意顺序跨内容、文件名、应用名、记录类型（`图片` / `image`、`文件` / `file`、`代码` / `code`、`链接` / `url`、`文本` / `text`、`颜色` / `color`、`局域网` / `lan`）、格式（`png`、`jpg` / `jpeg`、`pdf`、`gif`、`yml` / `yaml`）、标签（`重要` 或自定义标签名）以及相对日期（`今天` / `today`、`昨天` / `yesterday`、`本周`、`上周`、`本月`、`上月`）组合筛选。

```text
image finder a png
图片 访达 a png
"file not found" terminal
```

用双引号括起的短语按连续字面匹配，不会展开为类型、应用别名或格式条件。常见中英文应用名和简称（如 `访达` / `Finder`、`微信` / `WeChat` / `wx`、`vscode`）可跨系统语言互认，也支持无空格组合（如 `微信图片`、`访达截图`、`微信发票`）。

## 输入规则

1. 在搜索框的开头或空格之后输入 `/`，规则列表会打开。
2. 用方向键和 **Return** 选择规则，或按规则的序号。
3. 输入值。
4. 按空格键结束这条规则。
5. 输入关键词，或再按 `/` 添加另一条规则。

也可以不打开 `/` 列表，直接输入 `app:Safari`、`type:image` 或 `-app:Terminal`。通过 `/` 插入的规则按 **⌫** 可整条删除。规则列表打开时，再按一次 `/` 可以输入斜杠本身。

规则和关键词可以一起使用。`app:Xcode lang:swift error` 会找出来自 Xcode、含有「error」的 Swift 文本。

## 规则

每条规则都有以 `-` 开头的排除形式。

| 规则 | 排除 | 筛选依据 |
|---|---|---|
| `app:` | `-app:` | 记录来源的应用。 |
| `date:` | `-date:` | 复制的时间。 |
| `type:` | `-type:` | 记录的类型。 |
| `lang:` | `-lang:` | 代码语言。 |
| `len:` | `-len:` | 文本长度。 |

### app

应用名称，不区分大小写，写出名称的一部分即可。多个应用用 `+` 连接，名称里有空格时加引号。

```text
app:Safari
app:Safari+Chrome
app:"Google Chrome"
-app:Terminal
```

### date

一个日期或一段时间。多个条件用 `+` 连接。

| 取值 | 含义 |
|---|---|
| `2026-02-24` | 那一天。也支持 `YY-MM-DD`、`YYYY/MM/DD` 和 `YYYY.MM.DD`。 |
| `today`、`yesterday` | 今天、昨天。 |
| `this week`、`last week` | 本周、上周（自然周）。 |
| `this month`、`last month` | 本月、上月（自然月）。 |
| `this year`、`last year` | 今年、去年（自然年）。 |
| `last 7 days`、`last 2 weeks` | 从现在往前数的最近几天或几周。 |

```text
date:today
date:last week
date:today+yesterday
-date:2026-02-24
```

### type

`image`、`code`、`text`、`url`、`file`、`color`、`lan` 中的一个或多个，用 `+` 或 `|` 连接。

- `text` 包含富文本。
- `lan` 表示通过 [局域网共享](../guides/lan-sharing.md) 从其他设备收到的记录。

```text
type:image
type:image+code
-type:file
```

### lang

代码语言，不区分大小写。多个语言用 `+` 或 `|` 连接。

可用的值：`swift`、`python`（`py`）、`javascript`（`js`）、`typescript`（`ts`）、`java`、`c#`（`csharp`）、`c++`（`cpp`）、`go`、`rust`、`ruby`（`rb`）、`php`、`html`、`css`、`sql`、`shell`（`bash`、`zsh`、`sh`）、`json`、`xml`、`yaml`（`yml`）、`markdown`（`md`），以及代表其他语言代码的 `code`。

```text
lang:swift
lang:swift+python
-lang:json
```

### len

文本的长度，以字符计。以 `<`、`>` 或 `=` 开头；只写数字表示相等。只筛选文本，其他类型仍会显示，但排在后面。`size:` 的用法相同。

```text
len:<100
len:>1000
-len:<20
```

## 正则表达式

把表达式放在两个斜杠之间，就会按正则表达式搜索。搜索区分大小写。

```text
/\d{4}-\d{2}-\d{2}/
/^https?:\/\//
/(foo|bar)_\w+/
```

正则表达式会搜索每条记录的文本，历史记录很多时可能需要一点时间。无效的表达式不会返回结果。
