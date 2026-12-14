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

## Release-coupled publishing

Edit code and `docs/guide/` in the same pull request against `main`. The live website
([deckclip.app/docs](https://deckclip.app/docs)) and the [GitHub wiki](https://github.com/yuzeguitarist/Deck/wiki)
publish from the `docs-live` branch, not from unreleased `main`.

When a pull request touches `docs/guide/`, `.github/workflows/docs.yml` runs
`scripts/docs_publish.py` and comments with its delivery plan:

- **Held until the next release (automatic):** any change that also modifies app, CLI, sync,
  or release-note files; mentions an unreleased version or unreleased code PR/issue; adds a new
  page to `nav.json`; documents UI labels added since the latest release tag; or depends on
  unreleased guide edits when dry-run merged onto `docs-live`.
- **Published immediately (automatic):** guide-only (or legal/press-coupled) fixes with no
  unreleased signals that apply cleanly to `docs-live` and pass `scripts/check_docs.py`. On
  merge to `main`, `docs.yml` applies only the `docs/guide/` diff to `docs-live` via 3-way
  merge, rebuilds the wiki, and triggers a website deploy.
- **Explicit overrides:** add the `docs: publish now` or `docs: next release` PR label (or a
  `Docs-Release: live` / `Docs-Release: next` commit trailer for direct pushes).
- **On release:** `announce-release.yml` advances `docs-live` append-only to the published
  release tag, rebuilds the wiki from `docs-live`, and then redeploys the website so the new
  release and its user guide go live together.

Check which guide edits on `main` are waiting for the next release:

```sh
python3 scripts/docs_publish.py status
```
