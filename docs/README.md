# Documentation

| Folder | Contents | Published at |
|---|---|---|
| [`guide/`](guide/) | User guide, in English and Simplified Chinese | [deckclip.app/docs](https://deckclip.app/docs), and the English pages in the [wiki](https://github.com/yuzeguitarist/Deck/wiki) |

## User guide

```
guide/
  nav.json        sections and page order
  en/             English
  zh-cn/          Simplified Chinese, same tree as en/
  images/         images shared by both languages
```

- Every page exists in each language at the same path. `guide/en/get-started/installation.md`
  is published at `/docs/get-started/installation`, and `guide/zh-cn/…` at `/zh-cn/docs/…`.
- Only pages listed in `nav.json` are published.
- File and folder names are lowercase English words joined by hyphens.

Each page starts with front matter:

```markdown
---
title: Installation
description: Download Deck, move it to Applications and give it the permissions it needs.
---
```

- Headings start at `##`.
- Notes use GitHub alerts: `> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]`, `> [!WARNING]`.
- Links to other pages use relative paths to their files, such as `[Search](../guides/search.md)`.

Check the guide before opening a pull request:

```sh
python3 scripts/check_docs.py
```
