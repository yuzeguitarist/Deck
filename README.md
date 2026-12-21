<a href="https://deckclip.app">
    <img width="1024" alt="The modern, native, privacy-first clipboard manager for macOS." src="photos/Deck.webp">
</a>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#install">Install</a> ·
  <a href="#quick-start">Quick Start</a> ·
  <a href="#integrations">Integrations</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="https://deckclip.app/docs">Docs</a> ·
  <a href="#support-deck">Support</a> ·
  <a href="#license">License</a> ·
  <a href="https://deckclip.app">Website</a> ·
  <a href="README_CN.md">中文</a>
</p>

<p align="center">
  <a href="https://deckclip.app">
    <img src="https://img.shields.io/badge/platform-macOS_14+-blue?style=flat-square" alt="macOS 14+ clipboard manager">
    <img src="https://img.shields.io/badge/swift-5.9+-F05138?style=flat-square&logo=swift&logoColor=white" alt="Built with Swift 5.9+">
    <img src="https://img.shields.io/badge/license-source--available-blue?style=flat-square" alt="Source-available under the Deck License">
  </a>
</p>

---

## Features

### Clipboard History & Search

- Records text, images, files, colors, links, and rich text.
- Search by keyword, regex, or type — with on-device **semantic search** powered by NLEmbedding.
- Slash-triggered search rules: filter by app, date, or type (include/exclude, multi-value).
- Per-item custom titles — searchable, and synced across devices.
- Tags and smart categories.
- Context-aware ordering: items sorted by relevance to the current app.

### Smart Features

- **Smart Rules** — automated workflows with condition matching and actions, including JavaScript script plugins.
- **OCR** — automatically extracts text from images in the background (Vision framework, multi-language).
- **Cursor Assistant** — triple-tap Shift to get context-aware clipboard suggestions at your cursor, with trigger-word matching and template integration.
- **Template Library** — save reusable clipboard templates with color coding and cursor-position paste.
- **Text Transformations** — JSON format/minify, Base64, URL encode/decode, case conversion, timestamp parsing, MD5 hash, line sort/dedup, and more.
- **IDE Source Anchor** — copies from VS Code, Xcode, JetBrains, Cursor, or Windsurf automatically capture file path + line number; click to jump back.
- **Figma Detection** — recognizes Figma clipboard content with a dedicated preview.
- **Link Preview** with one-tap QR code generation.
- **Link Cleaner** — strips tracking parameters from URLs.
- **Instant Calculation** — copy a math expression, see the result immediately.
- **Smart Text Detection** — identifies emails, URLs, phone numbers, code language, JWT tokens, and more.

### Privacy & Security

- **Local-first** — your data stays on your Mac by default.
- **Touch ID / Face ID** unlock before opening the panel.
- **Sensitive data filtering** — auto-detects bank card numbers and identity/passport numbers via Luhn algorithm; skips capture.
- **Window-aware protection** — detects sensitive window titles (password fields, login pages) and pauses capture automatically.
- **Clipboard steganography** — embed hidden messages in images or zero-width text.
- **Screen share detection** — optionally hides the panel during screen sharing or recording.
- **Pause mode** — temporarily stop capturing with one click.

### Sync & Sharing

- **LAN Sharing** with AES-GCM encryption and TOTP verification.
- **Direct IP Connection** — connect to peers by IP address, bypassing VPN or Bonjour issues.

### Workflow

- **Queue mode** — paste multiple items in sequence.
- **Keyboard-first** design with optional Vim mode.
- **Typing paste** — type clipboard content character-by-character instead of pasting.
- **Siri Shortcuts** — query recent clipboard items via App Intents.
- **CLI Bridge** — local automation and external integrations from the terminal.
- **Data export** — export your clipboard history.
- **Usage statistics** — all computed locally, never uploaded.
- Import from Paste, Maccy, PasteNow, Flycut, PasteBar and CliperX.
- Auto updates with daily checks (or manual check in Settings).
- Missing-file warnings with auto-cleanup after closing the panel.

## Integrations

- **[Deck × Orbit](https://github.com/yuzeguitarist/Orbit)** — radial app switcher + file hub. Cursor ring, long-press trigger, drag-to-quit, file AirDrop/trash.

## Install

### Homebrew

```bash
brew install --cask yuzeguitarist-deck
```

### Manual

1. Download the latest `.dmg` from [Releases](https://github.com/yuzeguitarist/Deck/releases).
2. Drag `Deck.app` into **Applications**.
3. Open Deck and follow the welcome window. It helps you set up Deck and grant **Device Control and Data Access** (**Accessibility** before macOS 27), which Deck needs to paste into other apps.

Deck is signed with a Developer ID and notarized by Apple, so it opens normally after download.

### Updating from 1.4.5 or Earlier

Starting with 1.4.6, Deck uses a new signature, so macOS treats it as a new app:

- In `System Settings → Privacy & Security → Device Control and Data Access` (`Accessibility` before macOS 27), select the old Deck entry, click **−** to remove it, then add Deck again and turn it on.
- If a keychain prompt appears on first launch, enter your login password and choose **Always Allow**.

> The official app is the supported way to run Deck. To build it from source, see [DEVELOPMENT.md](DEVELOPMENT.md).

## Requirements

- macOS 14.0+
- Apple Silicon or Intel

## Quick Start

1. Launch Deck.
2. Press `Cmd + Shift + V` to open the panel (installs updated from 1.4.5 or earlier keep `Cmd + P`).
3. Arrow keys to navigate, `Enter` to paste.

### Default Shortcuts

| Shortcut | Action |
|----------|--------|
| `Cmd + Shift + V` | Open Deck |
| `Enter` | Paste selected |
| `Shift + Enter` | Paste as plain text |
| `Cmd + Number` | Quick paste (1–9) |
| `Option + Q` | Toggle queue mode |
| `Space` | Toggle preview |
| `Esc` | Close |

- Start typing right after opening the panel to search.
- Scroll the mouse wheel on the history list to switch focus.

More shortcuts and Vim mode are in Settings.

## Screenshots

<p align="center">
  <a href="https://deckclip.app">
    <img src="photos/DeckView.webp" alt="Deck clipboard manager main interface showing clipboard history search and preview" width="1024">
  </a>
</p>
<p align="center">
  <a href="https://deckclip.app">
    <img src="photos/ai-chat.webp" alt="Deck AI-powered clipboard assistant for macOS" width="1024">
  </a>
</p>

## Support Deck

<p align="center">
  <strong>If Deck makes your day a bit smoother, consider supporting its development:</strong>
</p>

<p align="center">
  <a href="https://ko-fi.com/yuzeguitar">
    <img src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Ko--fi-FF5E5B?style=for-the-badge&logo=kofi&logoColor=white" alt="Buy Me a Coffee on Ko-fi">
  </a>
</p>

<p align="center">
  International supporters → Ko-fi
</p>

<p align="center">
  China mainland → WeChat Pay / Alipay
</p>

<p align="center">
  <a href="https://deckclip.app/zh-cn/support-development">
  <img src="photos/buy_me_a_coffee.webp" alt="WeChat Pay and Alipay QR code" width="320">
  </a>
</p>

## License

Deck is **source-available**. Eligible users may read, build and modify Deck for their own use under
the [Deck License](LICENSE.md). Redistribution, sale and incorporation into another product or service
are prohibited. The official application is free for eligible users, including at work, under the
[End User License Agreement](legal/EULA.md).

**Prohibition on AI training and evaluation.** No person or organization may use the source code to
train, fine-tune, distil, benchmark or evaluate AI models. This prohibition extends to non-commercial
uses and internal research.

The rules on AI, including what AI coding assistants may do with the code, are explained in the
[AI Usage Policy](legal/AI_USAGE.md). Contributions are welcome under the
[Contributor License Agreement](legal/CLA.md). All legal documents are listed in
[legal/](legal/README.md).

Licensing questions → legal@deckclip.app

## Notice of exclusion concerning Anthropic, PBC

**No grant of rights.** The Licensor grants no rights under the [Deck License](LICENSE.md) or the
[End User License Agreement](legal/EULA.md) to Anthropic, PBC or any other Excluded Party as defined
in Section 1.1 of the Deck License. This exclusion extends to related entities, their current employees
and those employees’ spouses and relatives, including lineal and collateral relatives and relatives by
marriage or adoption. It applies equally to persons acting in a personal capacity. These parties have
no permission under those instruments to access, read, copy or modify the source code, or to install,
run or otherwise use Deck.

**Restriction applicable to all persons.** Section 7.9 of the Deck License prohibits the use of
Claude, Claude Code and other Anthropic systems to access, read, index, analyse, review, modify or
otherwise process any part of the licensed material. This prohibition applies to direct and indirect
access, including through third-party services, irrespective of data retention, training or evaluation.

Former employment or ordinary use of Claude alone does not disqualify a person. Eligible users may
continue to use Claude with their own unrelated content in Deck. Other AI tools remain subject to the
[AI Usage Policy](legal/AI_USAGE.md) and the Deck License. The applicable agreements govern in full.

## Support

- [Report a Bug](https://github.com/yuzeguitarist/Deck/issues/new?template=bug_report_en.yml)
- [Request a Feature](https://github.com/yuzeguitarist/Deck/issues/new?template=feature_request_en.yml)
- [Discussions](https://github.com/yuzeguitarist/Deck/discussions)

---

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
  Copyright © 2024-2026 Yuze Pan. All rights reserved.
</p>
