<p align="center">
  <a href="https://deckclip.app">
    <img width="1024" alt="Deck — The modern, native, privacy-first clipboard manager for macOS." src="photos/Deck.webp">
  </a>
</p>

<p align="center">
  <strong>Clipboard history, built-in AI, Rust CLI &amp; MCP, and end-to-end encrypted sync — local-first, fast, and free.</strong>
</p>

<p align="center">
  <a href="https://github.com/yuzeguitarist/Deck/releases/latest">
    <img src="https://img.shields.io/github/v/release/yuzeguitarist/Deck?style=flat-square&label=release&color=3a3a3c&labelColor=1c1c1e" alt="Latest release">
  </a>
  <a href="https://deckclip.app/download">
    <img src="https://img.shields.io/badge/macOS-14%2B%20Universal-3a3a3c?style=flat-square&logo=apple&logoColor=white&labelColor=1c1c1e" alt="macOS 14+ Apple Silicon & Intel">
  </a>
  <a href="DEVELOPMENT.md">
    <img src="https://img.shields.io/badge/built_with-Swift_6_%26_Rust-3a3a3c?style=flat-square&labelColor=1c1c1e" alt="Built with Swift 6 and Rust">
  </a>
  <a href="LICENSE.md">
    <img src="https://img.shields.io/badge/license-Deck_License-3a3a3c?style=flat-square&labelColor=1c1c1e" alt="Deck License (source-available)">
  </a>
</p>

<p align="center">
  <a href="https://deckclip.app">Website</a> ·
  <a href="https://deckclip.app/docs">Docs</a> ·
  <a href="https://deckclip.app/plugins">Plugins</a> ·
  <a href="#install">Install</a> ·
  <a href="#quick-start">Shortcuts</a> ·
  <a href="#support-deck">Support</a> ·
  <a href="https://deckclip.app/changelog">Changelog</a> ·
  <a href="README_CN.md">中文</a>
</p>

---

## Features

### Clipboard, Search & Previews

<sub>Docs: <a href="https://deckclip.app/docs/guides/history">History</a> · <a href="https://deckclip.app/docs/guides/search">Search</a> · <a href="https://deckclip.app/docs/guides/previews">Previews &amp; OCR</a> · <a href="https://deckclip.app/docs/reference/search-syntax">Search Syntax</a></sub>

- **Every copy, cleanly organized** — Captures text, rich text, images, files, links, code, colors, and Figma layers across horizontal, vertical, and compact layouts, with tags, custom titles, multi-select batch actions, inline text editing, and panel pinning.
- **Instant hybrid search** — Combine keywords, exact phrases, regex, `/rules` (`app:`, `date:`, `type:`, `lang:`, `len:`), and on-device semantic search (`NLEmbedding`), with context-aware ordering for your active app.
- **Rich previews & background OCR** — Syntax-highlighted code, LaTeX math rendering, decoded JWTs, instant calculations, link cleaning with QR codes, **IDE Source Anchor** jump-back (VS Code, Xcode, JetBrains, Cursor, Windsurf, Sublime Text, Zed, Antigravity), and isolated Vision OCR (<kbd>⇧</kbd> <kbd>↩</kbd> pastes recognized image text directly).

### Built-in AI, CLI & MCP

<sub>Docs: <a href="https://deckclip.app/docs/automation/ai-assistant">AI Assistant</a> · <a href="https://deckclip.app/docs/automation/cli">deckclip CLI</a> · <a href="https://deckclip.app/docs/automation/mcp">MCP</a></sub>

- **AI Chat** — Floating assistant (<kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>Space</kbd>) that searches and organizes your clipboard history, reads attached files, PDFs, Word documents, and read-only folders, remembers preferences and encrypted work notes, and asks before destructive actions.
- **Bring your own model** — Connect existing ChatGPT, Claude, Cursor, or Gemini subscriptions, API keys (OpenAI, Anthropic, OpenRouter, OpenAI-compatible), or local servers (Ollama, LM Studio).
- **`deckclip` CLI & MCP Server** — Native Rust command-line tool sharing accounts and chats with Deck, supporting interactive terminal chat (`@` clips, `!` commands), scripted pipes, history queries, and one-command MCP setup for Cursor, Codex, OpenCode, and Claude Desktop.

```sh
deckclip                                        # interactive AI chat with clipboard context
git diff | deckclip -p "Summarize diff" --copy  # scriptable AI pipe
deckclip mcp                                    # connect clipboard to MCP clients
```

### Sync & Sharing

<sub>Docs: <a href="https://deckclip.app/docs/guides/sync">Sync Across Devices</a> · <a href="https://deckclip.app/docs/guides/lan-sharing">Share Between Macs</a> · <a href="DeckSync/README.md">DeckSync Architecture</a></sub>

- **End-to-end encrypted sync** — Sync history and tags through iCloud or directly over your local network and Bluetooth with no internet required, supporting QR pairing, Keychain or pairing-only keys, and resumable chunked originals up to 2 GB (powered by `DeckSync` with hybrid post-quantum encryption and TLA+-verified protocols).
- **Remote Mac AI** — Let a paired iPhone ask questions through your Mac's AI accounts and models over an end-to-end encrypted channel.
- **LAN Sharing** — Send items and tag groups directly between Macs over local discovery or direct IP, with transport encryption and mutual verification in security mode.

### Privacy & Security

<sub>Docs: <a href="https://deckclip.app/docs/guides/privacy">Privacy &amp; Security</a> · <a href="SECURITY.md">Security Policy</a></sub>

- **Local-first by default** — Your history stays on your Mac, with zero telemetry unless you explicitly opt in.
- **Touch ID & AES-256 disk encryption** — Turning on biometric protection encrypts your entire clipboard database on disk (Keychain-backed) and locks panel access, CLI reads, and exports.
- **Automatic protection** — Skips password managers, sensitive window titles, bank card numbers (Luhn), and ID/passport/SSN numbers; hide the panel from screen sharing and recordings, pause capture in one click, or hide encrypted notes with clipboard steganography.

### Workflow & Plugins

<sub>Docs: <a href="https://deckclip.app/docs/guides/paste">Paste &amp; Queue</a> · <a href="https://deckclip.app/docs/automation/smart-rules">Smart Rules &amp; Plugins</a> · <a href="https://deckclip.app/docs/automation/shortcuts">Siri Shortcuts</a> · <a href="https://deckclip.app/docs/get-started/migrate">Migrate</a></sub>

- **Paste Stack, Queue & Typing Paste** — Collect copies as you go in a floating Paste Stack, queue items to paste sequentially, or type text character-by-character where pasting is blocked.
- **Cursor Assistant & Template Library** — Triple-tap <kbd>Shift</kbd> for context-aware suggestions and reusable template libraries right at your cursor.
- **Smart Rules & Script Plugins** — Automate tagging, 18 built-in offline transforms, auto-deletion, and sandboxed JavaScript plugins; browse or publish plugins at **[deckclip.app/plugins](https://deckclip.app/plugins)**.
- **Shortcuts, migration & integrations** — Optional Vim navigation, Siri Shortcuts, local usage stats, one-click import from Paste, Maccy, PasteNow, Flycut, PasteBar, and CliperX, plus **[Orbit](https://github.com/yuzeguitarist/Orbit)** integration (radial app switcher & file hub).

---

## Screenshots

<p align="center">
  <img src="photos/DeckView.webp" alt="Deck dark clipboard panel showing clipboard history, tags, and previews" width="1024">
  <br>
  <sub>Clipboard history panel (dark appearance) with instant search, tags, and rich previews</sub>
</p>

<table>
  <tr>
    <td width="448" align="center">
      <img src="photos/ai-chat.webp" alt="Deck built-in AI chat window with clipboard context" width="448">
      <br>
      <sub>Built-in AI chat with clipboard search and paste</sub>
    </td>
    <td width="448" align="center">
      <img src="photos/terminal.webp" alt="deckclip interactive terminal interface for clipboard search and AI chat" width="448">
      <br>
      <sub><code>deckclip</code> terminal UI for clipboard search and AI chat</sub>
    </td>
  </tr>
</table>

<p align="center">
  <sub>Click any screenshot to enlarge · More visuals in the <a href="https://deckclip.app/press">Press Kit</a></sub>
</p>

---

## Install

Requires **macOS 14.0+** (Apple Silicon or Intel). Official builds are signed with a Developer ID and notarized by Apple.

1. Download the latest `.dmg` from **[deckclip.app/download](https://deckclip.app/download)** or **[GitHub Releases](https://github.com/yuzeguitarist/Deck/releases)**.
2. Drag `Deck.app` into **Applications** and open it.

Or install via Homebrew:

```bash
brew install --cask yuzeguitarist-deck
```

> First-time setup, direct paste permissions (including macOS 27.3+), and upgrading from 1.4.5 or earlier are covered in the **[Installation Guide](https://deckclip.app/docs/get-started/installation)**. To build from source, see **[DEVELOPMENT.md](DEVELOPMENT.md)**.

## Quick Start

<table>
  <tr>
    <td width="149" align="center"><kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>V</kbd><br><sub>Open Deck</sub></td>
    <td width="149" align="center"><kbd>↩</kbd> / <kbd>⇧</kbd> <kbd>↩</kbd><br><sub>Paste / Plain &amp; OCR</sub></td>
    <td width="149" align="center"><kbd>⌘</kbd> <kbd>1</kbd>–<kbd>9</kbd><br><sub>Quick paste</sub></td>
    <td width="149" align="center"><kbd>Space</kbd><br><sub>Preview</sub></td>
    <td width="149" align="center"><kbd>⌥</kbd> <kbd>Q</kbd><br><sub>Queue mode</sub></td>
    <td width="149" align="center"><kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>Space</kbd><br><sub>AI chat</sub></td>
  </tr>
</table>

Start typing right after opening the panel to search. Full walkthrough in **[Quick Start](https://deckclip.app/docs/get-started/quick-start)** and all **[Keyboard Shortcuts](https://deckclip.app/docs/reference/keyboard-shortcuts)**.

---

## Support Deck

Deck is free for personal and commercial use. If it makes your day smoother, consider supporting its continued development:

<table>
  <thead>
    <tr>
      <th width="448" align="center">International · Ko-fi</th>
      <th width="448" align="center">China Mainland · WeChat Pay / Alipay</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td align="center" valign="middle">
        <br>
        <a href="https://ko-fi.com/yuzeguitar">
          <img src="https://img.shields.io/badge/Buy_Me_a_Coffee-Ko--fi-FF5E5B?style=for-the-badge&logo=ko-fi&logoColor=white" alt="Buy Me a Coffee on Ko-fi">
        </a>
        <br><br>
        <sub>One-time or monthly support via <a href="https://ko-fi.com/yuzeguitar">ko-fi.com/yuzeguitar</a></sub>
        <br>
        <sub>More options at <a href="https://deckclip.app/support-development">deckclip.app/support-development</a></sub>
        <br><br>
      </td>
      <td align="center" valign="middle">
        <a href="https://deckclip.app/zh-cn/support-development">
          <img src="photos/buy_me_a_coffee.webp" alt="WeChat Pay and Alipay QR code" width="300">
        </a>
      </td>
    </tr>
  </tbody>
</table>

---

## License

Deck is **source-available**. Eligible users may read, build, and modify the source code for their own use under the [Deck License](LICENSE.md); redistribution, sale, and incorporation into another product or service are prohibited. Official builds are free for eligible users, including at work, under the [End User License Agreement](legal/EULA.md).

Source code may not be used to train, fine-tune, distill, benchmark, or evaluate AI models ([AI Usage Policy](legal/AI_USAGE.md)). Anthropic, PBC and other Excluded Parties receive no rights under the license, and no one may use Claude or other Anthropic systems to access or process the licensed material — see [Section 3.4](LICENSE.md#3-acceptance) and [Section 7.9](LICENSE.md#7-artificial-intelligence-and-text-and-data-mining) of the Deck License.

Contributions are welcome under the [Contributor License Agreement](legal/CLA.md). All legal documents are indexed in [legal/](legal/README.md). Licensing inquiries: [legal@deckclip.app](mailto:legal@deckclip.app).

## Community

<p>
  <a href="https://deckclip.app/docs">Docs</a> ·
  <a href="https://deckclip.app/support">Help &amp; FAQ</a> ·
  <a href="https://github.com/yuzeguitarist/Deck/issues/new?template=bug_report_en.yml">Report a Bug</a> ·
  <a href="https://github.com/yuzeguitarist/Deck/issues/new?template=feature_request_en.yml">Request a Feature</a> ·
  <a href="https://github.com/yuzeguitarist/Deck/discussions">Discussions</a> ·
  <a href="SECURITY.md">Security Policy</a>
</p>

## Star History

<a href="https://deckclip.app">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/image?repos=yuzeguitarist/Deck&type=timeline&theme=dark&legend=top-left" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/image?repos=yuzeguitarist/Deck&type=timeline&legend=top-left" />
    <img alt="Deck clipboard manager GitHub star history" src="https://api.star-history.com/image?repos=yuzeguitarist/Deck&type=timeline&legend=top-left" />
  </picture>
</a>

---

<p align="center">
  Licensed under the <a href="LICENSE.md">Deck License</a> · Official builds under the <a href="legal/EULA.md">Deck EULA</a>
</p>
