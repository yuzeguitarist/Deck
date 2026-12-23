<p align="center">
  <a href="https://deckclip.app/zh-cn">
    <img width="1024" alt="Deck — 现代、原生、隐私优先的 macOS 剪贴板管理器" src="photos/Deck.webp">
  </a>
</p>

<p align="center">
  <strong>剪贴板历史、内置 AI、Rust CLI 与 MCP，以及端到端加密同步 —— 本地优先、高速、免费。</strong>
</p>

<p align="center">
  <a href="https://github.com/yuzeguitarist/Deck/releases/latest">
    <img src="https://img.shields.io/github/v/release/yuzeguitarist/Deck?style=flat-square&label=release&color=3a3a3c&labelColor=1c1c1e" alt="最新版本">
  </a>
  <a href="https://deckclip.app/zh-cn/download">
    <img src="https://img.shields.io/badge/macOS-14%2B%20Universal-3a3a3c?style=flat-square&logo=apple&logoColor=white&labelColor=1c1c1e" alt="macOS 14+ Apple Silicon 与 Intel">
  </a>
  <a href="DEVELOPMENT.md">
    <img src="https://img.shields.io/badge/built_with-Swift_6_%26_Rust-3a3a3c?style=flat-square&labelColor=1c1c1e" alt="基于 Swift 6 与 Rust 构建">
  </a>
  <a href="legal/zh-CN/LICENSE.md">
    <img src="https://img.shields.io/badge/license-Deck_License-3a3a3c?style=flat-square&labelColor=1c1c1e" alt="源码公开，适用 Deck 许可证">
  </a>
</p>

<p align="center">
  <a href="https://deckclip.app/zh-cn">官网</a> ·
  <a href="https://deckclip.app/zh-cn/docs">文档</a> ·
  <a href="https://deckclip.app/zh-cn/plugins">插件商店</a> ·
  <a href="#安装">安装</a> ·
  <a href="#快速开始">快捷键</a> ·
  <a href="#支持开发">支持开发</a> ·
  <a href="https://deckclip.app/zh-cn/changelog">更新日志</a> ·
  <a href="README.md">English</a>
</p>

---

## 功能特性

### 剪贴板、搜索与预览

<sub>文档：<a href="https://deckclip.app/zh-cn/docs/guides/history">历史与整理</a> · <a href="https://deckclip.app/zh-cn/docs/guides/search">搜索</a> · <a href="https://deckclip.app/zh-cn/docs/guides/previews">预览与 OCR</a> · <a href="https://deckclip.app/zh-cn/docs/reference/search-syntax">搜索语法</a></sub>

- **全类型记录与高效整理** — 支持文本、富文本、图片、文件、链接、代码、颜色与 Figma 图层；提供底部横向、侧边纵向与紧凑列表布局，支持标签、自定义标题、多选批量操作、就地编辑文本与固定面板。
- **毫秒级混合搜索** — 自由组合多关键词、精确短语、正则表达式、`/` 搜索规则（`app:`、`date:`、`type:`、`lang:`、`len:`）以及离线语义搜索（`NLEmbedding`），并可根据当前应用上下文调整排序。
- **智能预览与后台 OCR** — 代码高亮、LaTeX 数学公式渲染、JWT 解码、算式即时计算、链接净化与二维码生成、**IDE 源码回跳**（VS Code、Xcode、JetBrains、Cursor、Windsurf、Sublime Text、Zed、Antigravity），以及独立进程的 Vision OCR（按 <kbd>⇧</kbd> <kbd>↩</kbd> 直接粘贴图片识别文字）。

### 内置 AI、CLI 与 MCP

<sub>文档：<a href="https://deckclip.app/zh-cn/docs/automation/ai-assistant">AI 助手</a> · <a href="https://deckclip.app/zh-cn/docs/automation/cli">deckclip 命令行</a> · <a href="https://deckclip.app/zh-cn/docs/automation/mcp">MCP</a></sub>

- **独立 AI 聊天窗** — 按 <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>Space</kbd> 呼出，可检索并整理剪贴板历史，支持附加文件、PDF、Word 与只读文件夹，提供偏好记忆与加密工作笔记，敏感操作前需你确认。
- **接入你已有的模型** — 支持直接连接 ChatGPT、Claude、Cursor、Gemini 订阅，OpenAI / Anthropic / OpenRouter / OpenAI 兼容 API，以及 Ollama、LM Studio 等本地模型。
- **`deckclip` 命令行与 MCP Server** — 原生 Rust 终端工具，与 Deck 共享账号与会话；支持终端对话（`@` 引用剪贴板、`!` 运行命令）、管道脚本调用、历史检索，以及一键配置 Cursor、Codex、OpenCode 与 Claude Desktop 的 MCP 接入。

```sh
deckclip                                        # 在终端里结合剪贴板与 AI 对话
git diff | deckclip -p "Summarize diff" --copy  # 管道调用 AI 并复制结果
deckclip mcp                                    # 一键配置 MCP 客户端
```

### 同步与共享

<sub>文档：<a href="https://deckclip.app/zh-cn/docs/guides/sync">跨设备同步</a> · <a href="https://deckclip.app/zh-cn/docs/guides/lan-sharing">Mac 间局域网共享</a> · <a href="DeckSync/README.md">DeckSync 架构</a></sub>

- **端到端加密同步** — 通过 iCloud 或无网可用的局域网 / 蓝牙直连在设备间同步历史与标签，支持扫码配对、iCloud 钥匙串或纯配对密钥，以及最大 2 GB 原件断点续传（底层 `DeckSync` 采用混合抗量子加密与 TLA+ 形式化协议验证）。
- **在 iPhone 上调用 Mac AI** — 已配对的 iPhone 可通过端到端加密通道直接使用本机 Mac 的 AI 账号与模型。
- **局域网共享** — 通过局域网发现或直连 IP 在 Mac 之间发送条目与分组，支持传输加密及安全模式下的双向身份验证。

### 隐私与安全

<sub>文档：<a href="https://deckclip.app/zh-cn/docs/guides/privacy">隐私与安全</a> · <a href="legal/zh-CN/SECURITY.md">安全策略</a></sub>

- **默认本地优先** — 历史数据保留在你的 Mac 本地，默认不上传任何遥测数据。
- **Touch ID 与 AES-256 落盘加密** — 开启生物识别保护后，整个剪贴板数据库会在本地全盘加密（密钥托管于系统钥匙串），并锁定面板、命令行读取与数据导出。
- **自动防护与隐写** — 自动跳过密码管理器、敏感窗口标题、银行卡号（Luhn）及证件号；支持在屏幕共享与录屏中隐藏面板、一键暂停记录，以及加密剪贴板隐写。

### 工作流与插件

<sub>文档：<a href="https://deckclip.app/zh-cn/docs/guides/paste">粘贴与队列</a> · <a href="https://deckclip.app/zh-cn/docs/automation/smart-rules">智能规则与插件</a> · <a href="https://deckclip.app/zh-cn/docs/automation/shortcuts">Siri 与快捷指令</a> · <a href="https://deckclip.app/zh-cn/docs/get-started/migrate">数据迁移</a></sub>

- **Paste Stack、队列模式与打字粘贴** — 在悬浮 Paste Stack 中边复制边收集、通过队列顺序粘贴，或在禁用粘贴的输入框中逐字输入。
- **光标助手与模板库** — 三连按 <kbd>Shift</kbd> 在光标旁呼出上下文推荐与可复用模板库。
- **智能规则与脚本插件** — 自动化标签、18 种离线文本转换、定时清理与沙盒 JavaScript 插件；可在 **[插件商店](https://deckclip.app/zh-cn/plugins)** 浏览与发布。
- **生态联动与迁移** — 可选 Vim 导航、Siri 快捷指令、本地使用统计，一键导入 Paste、Maccy、PasteNow、Flycut、PasteBar 与 CliperX 历史，并支持与 **[Orbit](https://github.com/yuzeguitarist/Orbit)** 联动（径向应用切换器与文件中转）。

---

## 截图

<p align="center">
  <img src="photos/DeckView.webp" alt="Deck 深色剪贴板历史主面板，展示搜索、标签与丰富预览" width="1024">
  <br>
  <sub>深色剪贴板历史主面板：即时搜索、标签分组与丰富预览</sub>
</p>

<table>
  <tr>
    <td width="448" align="center">
      <img src="photos/ai-chat.webp" alt="Deck 内置 AI 剪贴板助手" width="448">
      <br>
      <sub>内置 AI 聊天窗口：结合剪贴板上下文提问并粘贴</sub>
    </td>
    <td width="448" align="center">
      <img src="photos/terminal.webp" alt="deckclip 终端命令行交互界面，结合剪贴板历史与 AI 对话" width="448">
      <br>
      <sub><code>deckclip</code> 终端界面：命令行检索剪贴板与 AI 对话</sub>
    </td>
  </tr>
</table>

<p align="center">
  <sub>点击图片可查看大图 · 更多截图与素材见 <a href="https://deckclip.app/zh-cn/press">媒体资料包</a></sub>
</p>

---

## 安装

需要 **macOS 14.0+**（支持 Apple Silicon 与 Intel）。官方版本已通过 Apple Developer ID 签名与公证。

1. 前往 **[deckclip.app/zh-cn/download](https://deckclip.app/zh-cn/download)** 或 **[GitHub Releases](https://github.com/yuzeguitarist/Deck/releases)** 下载最新 `.dmg`。
2. 将 `Deck.app` 拖入 **Applications** 并打开。

也可以通过 Homebrew 安装：

```bash
brew install --cask yuzeguitarist-deck
```

> 首次配置、直接粘贴权限（含 macOS 27.3+ 说明）以及从 1.4.5 或更早版本升级指引，请参阅 **[安装指南](https://deckclip.app/zh-cn/docs/get-started/installation)**。如需从源码编译，请参阅 **[DEVELOPMENT.md](DEVELOPMENT.md)**。

## 快速开始

<table>
  <tr>
    <td width="149" align="center"><kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>V</kbd><br><sub>打开 Deck</sub></td>
    <td width="149" align="center"><kbd>↩</kbd> / <kbd>⇧</kbd> <kbd>↩</kbd><br><sub>粘贴 / 纯文本与 OCR</sub></td>
    <td width="149" align="center"><kbd>⌘</kbd> <kbd>1</kbd>–<kbd>9</kbd><br><sub>快捷粘贴</sub></td>
    <td width="149" align="center"><kbd>Space</kbd><br><sub>预览</sub></td>
    <td width="149" align="center"><kbd>⌥</kbd> <kbd>Q</kbd><br><sub>队列模式</sub></td>
    <td width="149" align="center"><kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>Space</kbd><br><sub>AI 聊天</sub></td>
  </tr>
</table>

打开面板后直接输入即可搜索，完整用法请参阅 **[快速开始](https://deckclip.app/zh-cn/docs/get-started/quick-start)** 与 **[快捷键列表](https://deckclip.app/zh-cn/docs/reference/keyboard-shortcuts)**。

---

## 支持开发

Deck 个人与商业皆可免费使用。如果它让你的日常更顺手，欢迎支持持续开发：

<table>
  <thead>
    <tr>
      <th width="448" align="center">中国大陆 · 微信 / 支付宝</th>
      <th width="448" align="center">海外用户 · Ko-fi</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td align="center" valign="middle">
        <a href="https://deckclip.app/zh-cn/support-development">
          <img src="photos/buy_me_a_coffee.webp" alt="微信/支付宝赞助收款码" width="300">
        </a>
      </td>
      <td align="center" valign="middle">
        <br>
        <a href="https://ko-fi.com/yuzeguitar">
          <img src="https://img.shields.io/badge/Buy_Me_a_Coffee-Ko--fi-FF5E5B?style=for-the-badge&logo=ko-fi&logoColor=white" alt="Ko-fi 赞助">
        </a>
        <br><br>
        <sub>通过 <a href="https://ko-fi.com/yuzeguitar">ko-fi.com/yuzeguitar</a> 请开发者喝杯咖啡</sub>
        <br>
        <sub>更多说明见 <a href="https://deckclip.app/zh-cn/support-development">deckclip.app/zh-cn/support-development</a></sub>
        <br><br>
      </td>
    </tr>
  </tbody>
</table>

---

## 许可证

Deck 是**源码公开（source-available）项目**。符合许可条件的用户可依据 [Deck 许可证](LICENSE.md)阅读源代码，并为自己使用而构建和修改，但不得分发、出售或并入其他产品或服务。官方构建版本依据[最终用户许可协议](legal/EULA.md)对符合条件的用户免费提供，包括在工作中使用。中文参考译本见 [legal/zh-CN](legal/zh-CN)（译本与英文原文不一致的，以英文原文为准）。

源代码不得用于训练、微调、蒸馏或评估 AI 模型（见 [AI 使用政策](legal/zh-CN/AI_USAGE.md)）。许可方不向 Anthropic, PBC 及其他被排除方授予任何权利，且任何人均不得使用 Claude 或其他 Anthropic 系统访问或处理受许可材料 —— 详见 Deck 许可证[第 3.4 条](legal/zh-CN/LICENSE.md#3-接受)与[第 7.9 条](legal/zh-CN/LICENSE.md#7-人工智能与文本和数据挖掘)。

欢迎贡献代码，提交前须同意[贡献者许可协议](legal/zh-CN/CLA.md)。全部法律文件见 [legal/](legal/README.md)。授权与法务咨询：[legal@deckclip.app](mailto:legal@deckclip.app)。

## 社区与反馈

<p>
  <a href="https://deckclip.app/zh-cn/docs">使用文档</a> ·
  <a href="https://deckclip.app/zh-cn/support">帮助与常见问题</a> ·
  <a href="https://github.com/yuzeguitarist/Deck/issues/new?template=bug_report_cn.yml">报告 Bug</a> ·
  <a href="https://github.com/yuzeguitarist/Deck/issues/new?template=feature_request_cn.yml">功能建议</a> ·
  <a href="https://github.com/yuzeguitarist/Deck/discussions">讨论区</a> ·
  <a href="legal/zh-CN/SECURITY.md">安全策略</a>
</p>

## Star History

<a href="https://deckclip.app/zh-cn">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/image?repos=yuzeguitarist/Deck&type=timeline&theme=dark&legend=top-left" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/image?repos=yuzeguitarist/Deck&type=timeline&legend=top-left" />
    <img alt="Deck macOS 剪贴板管理器 GitHub 星标历史" src="https://api.star-history.com/image?repos=yuzeguitarist/Deck&type=timeline&legend=top-left" />
  </picture>
</a>

---

<p align="center">
  源代码基于 <a href="LICENSE.md">Deck 许可证</a>授权 · 官方应用适用 <a href="legal/zh-CN/EULA.md">最终用户许可协议</a>
</p>
